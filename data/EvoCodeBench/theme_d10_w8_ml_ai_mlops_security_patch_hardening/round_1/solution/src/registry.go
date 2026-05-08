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

func (s *AppState) CreateModel(req CreateModelRequest) (*Model, error) {
	s.mu.Lock()
	defer s.mu.Unlock()

	// Check name uniqueness
	for _, m := range s.Models {
		if m.Name == req.Name {
			return nil, fmt.Errorf("model with name '%s' already exists", req.Name)
		}
	}

	validFrameworks := map[string]bool{"tensorflow": true, "pytorch": true, "onnx": true, "custom": true}
	if !validFrameworks[req.Framework] {
		return nil, fmt.Errorf("invalid framework: %s", req.Framework)
	}

	model := &Model{
		ID:           generateID(),
		Name:         req.Name,
		Framework:    req.Framework,
		Description:  req.Description,
		Author:       req.Author,
		InputSchema:  req.InputSchema,
		OutputSchema: req.OutputSchema,
		Labels:       req.Labels,
		Lineage:      req.Lineage,
		Versions:     make([]*ModelVersion, 0),
		CreatedAt:    time.Now(),
	}
	if model.Labels == nil {
		model.Labels = make(map[string]string)
	}

	s.Models[model.ID] = model
	return model, nil
}

func (s *AppState) GetModel(id string) (*Model, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	m, exists := s.Models[id]
	if !exists {
		return nil, fmt.Errorf("model not found")
	}
	return m, nil
}

func (s *AppState) ListModels(name, framework, labelKey, labelValue string, deployed *bool) []*Model {
	s.mu.RLock()
	defer s.mu.RUnlock()

	var result []*Model
	for _, m := range s.Models {
		if name != "" && !strings.Contains(strings.ToLower(m.Name), strings.ToLower(name)) {
			continue
		}
		if framework != "" && m.Framework != framework {
			continue
		}
		if labelKey != "" {
			v, ok := m.Labels[labelKey]
			if !ok || (labelValue != "" && v != labelValue) {
				continue
			}
		}
		if deployed != nil {
			hasDeployed := false
			for _, ver := range m.Versions {
				if ver.Status == "deployed" {
					hasDeployed = true
					break
				}
			}
			if *deployed != hasDeployed {
				continue
			}
		}
		result = append(result, m)
	}
	if result == nil {
		result = make([]*Model, 0)
	}
	return result
}

func (s *AppState) DeleteModel(id string) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	m, exists := s.Models[id]
	if !exists {
		return fmt.Errorf("model not found")
	}

	for _, v := range m.Versions {
		if v.Status == "deployed" {
			return fmt.Errorf("cannot delete model with deployed versions")
		}
	}

	// Remove model files
	modelDir := filepath.Join(s.Config.ModelStorageDir, m.Name)
	os.RemoveAll(modelDir)

	delete(s.Models, id)
	return nil
}

func (s *AppState) UploadVersion(modelID, version, releaseNotes string, binaryReader io.Reader, size int64) (*ModelVersion, error) {
	s.mu.Lock()
	defer s.mu.Unlock()

	m, exists := s.Models[modelID]
	if !exists {
		return nil, fmt.Errorf("model not found")
	}

	// Check version uniqueness
	for _, v := range m.Versions {
		if v.Version == version {
			return nil, fmt.Errorf("version %s already exists", version)
		}
	}

	// Store binary
	versionDir := filepath.Join(s.Config.ModelStorageDir, m.Name, version)
	os.MkdirAll(versionDir, 0755)
	binaryPath := filepath.Join(versionDir, "model.bin")

	f, err := os.Create(binaryPath)
	if err != nil {
		return nil, fmt.Errorf("failed to store model binary: %v", err)
	}
	written, err := io.Copy(f, binaryReader)
	f.Close()
	if err != nil {
		return nil, fmt.Errorf("failed to write model binary: %v", err)
	}
	os.Chmod(binaryPath, 0755)

	mv := &ModelVersion{
		Version:      version,
		Status:       "undeployed",
		BinaryPath:   binaryPath,
		ReleaseNotes: releaseNotes,
		UploadedAt:   time.Now(),
		Size:         written,
	}
	m.Versions = append(m.Versions, mv)
	return mv, nil
}

func (s *AppState) ListVersions(modelID string) ([]*ModelVersion, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	m, exists := s.Models[modelID]
	if !exists {
		return nil, fmt.Errorf("model not found")
	}
	return m.Versions, nil
}

func (s *AppState) GetVersionBinaryPath(modelID, version string) (string, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	m, exists := s.Models[modelID]
	if !exists {
		return "", fmt.Errorf("model not found")
	}
	for _, v := range m.Versions {
		if v.Version == version {
			return v.BinaryPath, nil
		}
	}
	return "", fmt.Errorf("version not found")
}

func (s *AppState) DeployVersion(modelID, version string) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	m, exists := s.Models[modelID]
	if !exists {
		return fmt.Errorf("model not found")
	}

	var target *ModelVersion
	for _, v := range m.Versions {
		if v.Version == version {
			target = v
			break
		}
	}
	if target == nil {
		return fmt.Errorf("version not found")
	}

	// Auto-undeploy current deployed version
	for _, v := range m.Versions {
		if v.Status == "deployed" {
			v.Status = "undeployed"
		}
	}

	target.Status = "deployed"
	return nil
}

func (s *AppState) UndeployVersion(modelID, version string) error {
	s.mu.Lock()
	defer s.mu.Unlock()

	m, exists := s.Models[modelID]
	if !exists {
		return fmt.Errorf("model not found")
	}

	for _, v := range m.Versions {
		if v.Version == version {
			if v.Status != "deployed" {
				return fmt.Errorf("version is not deployed")
			}
			v.Status = "undeployed"
			return nil
		}
	}
	return fmt.Errorf("version not found")
}

func (s *AppState) FindDeployedVersion(modelName string) (*Model, *ModelVersion, error) {
	s.mu.RLock()
	defer s.mu.RUnlock()

	for _, m := range s.Models {
		if m.Name == modelName {
			for _, v := range m.Versions {
				if v.Status == "deployed" {
					return m, v, nil
				}
			}
			return nil, nil, fmt.Errorf("no deployed version for model '%s'", modelName)
		}
	}
	return nil, nil, fmt.Errorf("model '%s' not found", modelName)
}

func (s *AppState) FindModelByName(modelName string) *Model {
	s.mu.RLock()
	defer s.mu.RUnlock()

	for _, m := range s.Models {
		if m.Name == modelName {
			return m
		}
	}
	return nil
}

// --- Persistence ---

type PersistedState struct {
	Models      map[string]*Model      `json:"models"`
	Users       map[string]*User       `json:"users"`
	UsersByName map[string]string      `json:"users_by_name"`
	UsersByKey  map[string]string      `json:"users_by_key"`
	Webhooks    map[string]*Webhook    `json:"webhooks"`
	AuditLog    []AuditEntry           `json:"audit_log"`
}

func (s *AppState) SaveState() error {
	s.mu.RLock()
	defer s.mu.RUnlock()

	ps := PersistedState{
		Models:      s.Models,
		Users:       s.Users,
		UsersByName: s.UsersByName,
		UsersByKey:  s.UsersByKey,
		Webhooks:    s.Webhooks,
		AuditLog:    s.AuditLog,
	}

	data, err := json.MarshalIndent(ps, "", "  ")
	if err != nil {
		return err
	}

	statePath := filepath.Join(s.Config.DataDir, "state.json")
	return os.WriteFile(statePath, data, 0644)
}

func (s *AppState) LoadState() error {
	s.mu.Lock()
	defer s.mu.Unlock()

	statePath := filepath.Join(s.Config.DataDir, "state.json")
	data, err := os.ReadFile(statePath)
	if err != nil {
		if os.IsNotExist(err) {
			return nil
		}
		return err
	}

	var ps PersistedState
	if err := json.Unmarshal(data, &ps); err != nil {
		return err
	}

	if ps.Models != nil {
		s.Models = ps.Models
	}
	if ps.Users != nil {
		s.Users = ps.Users
	}
	if ps.UsersByName != nil {
		s.UsersByName = ps.UsersByName
	}
	if ps.UsersByKey != nil {
		s.UsersByKey = ps.UsersByKey
	}
	if ps.Webhooks != nil {
		s.Webhooks = ps.Webhooks
	}
	if ps.AuditLog != nil {
		s.AuditLog = ps.AuditLog
	}
	return nil
}
