package schema

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

type Field struct {
	Type       string   `json:"type"`
	Required   bool     `json:"required"`
	Deprecated bool     `json:"deprecated,omitempty"`
	Aliases    []string `json:"aliases,omitempty"`
	Default    any      `json:"default,omitempty"`
}

type Schema struct {
	Version int              `json:"version"`
	Name    string           `json:"name"`
	Fields  map[string]Field `json:"fields"`
}

func LoadSchema(path string) (Schema, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return Schema{}, fmt.Errorf("read schema %s: %w", path, err)
	}
	var s Schema
	if err := json.Unmarshal(data, &s); err != nil {
		return Schema{}, fmt.Errorf("parse schema %s: %w", path, err)
	}
	if s.Version <= 0 {
		return Schema{}, fmt.Errorf("schema %s has invalid version %d", path, s.Version)
	}
	if len(s.Fields) == 0 {
		return Schema{}, fmt.Errorf("schema %s has no fields", path)
	}
	return s, nil
}

func LoadSchemasFromDir(dir string) ([]Schema, error) {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil, fmt.Errorf("read schema dir %s: %w", dir, err)
	}
	var files []string
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		if strings.HasSuffix(e.Name(), ".json") {
			files = append(files, filepath.Join(dir, e.Name()))
		}
	}
	if len(files) == 0 {
		return nil, fmt.Errorf("no schema files found in %s", dir)
	}
	var out []Schema
	for _, f := range files {
		s, err := LoadSchema(f)
		if err != nil {
			return nil, err
		}
		out = append(out, s)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Version < out[j].Version })
	return out, nil
}
