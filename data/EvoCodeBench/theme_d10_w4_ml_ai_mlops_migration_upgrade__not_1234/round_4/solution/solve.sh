#!/bin/bash
set -e
cd /app

# === Step 1: Rewrite registry.go with JSON format + auto-migration ===
cat > registry.go << 'EOF'
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

const registryFileJSON = "/app/models/registry.json"
const registryFileOld = "/app/models/registry.idx"

type RegistryEntry struct {
	Name    string   `json:"name"`
	Path    string   `json:"path"`
	Type    string   `json:"type"`
	Version int      `json:"version"`
	Created string   `json:"created"`
	Tags    []string `json:"tags"`
}

func loadRegistry() ([]RegistryEntry, error) {
	// Try JSON first
	if data, err := os.ReadFile(registryFileJSON); err == nil {
		var entries []RegistryEntry
		if err := json.Unmarshal(data, &entries); err != nil {
			return nil, fmt.Errorf("parse registry.json: %v", err)
		}
		return entries, nil
	}

	// Auto-migrate from old format
	f, err := os.Open(registryFileOld)
	if err != nil {
		if os.IsNotExist(err) {
			return nil, nil
		}
		return nil, err
	}
	defer f.Close()

	var entries []RegistryEntry
	scanner := bufio.NewScanner(f)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		parts := strings.Split(line, "|")
		if len(parts) != 5 {
			continue
		}
		ver := 1
		fmt.Sscanf(parts[3], "%d", &ver)
		entries = append(entries, RegistryEntry{
			Name:    parts[0],
			Path:    parts[1],
			Type:    parts[2],
			Version: ver,
			Created: parts[4],
			Tags:    []string{},
		})
	}
	if err := scanner.Err(); err != nil {
		return nil, err
	}

	// Write migrated JSON
	saveRegistry(entries)
	return entries, nil
}

func saveRegistry(entries []RegistryEntry) error {
	dir := filepath.Dir(registryFileJSON)
	if err := os.MkdirAll(dir, 0755); err != nil {
		return err
	}

	// Ensure Tags is never nil
	for i := range entries {
		if entries[i].Tags == nil {
			entries[i].Tags = []string{}
		}
	}

	data, err := json.MarshalIndent(entries, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(registryFileJSON, data, 0644)
}

func findEntry(entries []RegistryEntry, name string) *RegistryEntry {
	for i := range entries {
		if entries[i].Name == name {
			return &entries[i]
		}
	}
	return nil
}

func cmdList(args []string) {
	entries, err := loadRegistry()
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	if len(entries) == 0 {
		fmt.Println("No models registered.")
		return
	}
	fmt.Printf("%-20s %-10s %-8s %s\n", "NAME", "TYPE", "VERSION", "CREATED")
	for _, e := range entries {
		name := e.Name
		if len(e.Tags) > 0 {
			name = fmt.Sprintf("%s (%s)", e.Name, strings.Join(e.Tags, ", "))
		}
		fmt.Printf("%-20s %-10s %-8d %s\n", name, e.Type, e.Version, e.Created)
	}
}

func cmdRegister(args []string) {
	if len(args) < 2 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe register <name> <path>\n")
		os.Exit(1)
	}
	name := args[0]
	modelPath := args[1]

	absPath, err := filepath.Abs(modelPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	if _, err := os.Stat(filepath.Join(absPath, "model.meta")); err != nil {
		fmt.Fprintf(os.Stderr, "error: no model.meta found at %s\n", absPath)
		os.Exit(1)
	}

	meta, err := loadModelMeta(absPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	entries, err := loadRegistry()
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	if findEntry(entries, name) != nil {
		fmt.Fprintf(os.Stderr, "error: model '%s' already registered\n", name)
		os.Exit(1)
	}

	modelType := meta["type"]
	if modelType == "" {
		modelType = "unknown"
	}

	entries = append(entries, RegistryEntry{
		Name:    name,
		Path:    absPath,
		Type:    modelType,
		Version: 1,
		Created: time.Now().Format("2006-01-02"),
		Tags:    []string{},
	})

	if err := saveRegistry(entries); err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	fmt.Printf("Model '%s' registered successfully.\n", name)
}

func cmdRemove(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe remove <name>\n")
		os.Exit(1)
	}
	name := args[0]

	entries, err := loadRegistry()
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	found := false
	var newEntries []RegistryEntry
	for _, e := range entries {
		if e.Name == name {
			found = true
		} else {
			newEntries = append(newEntries, e)
		}
	}

	if !found {
		fmt.Fprintf(os.Stderr, "error: model '%s' not found\n", name)
		os.Exit(1)
	}

	if err := saveRegistry(newEntries); err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	fmt.Printf("Model '%s' removed.\n", name)
}

func cmdTag(args []string) {
	if len(args) < 2 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe tag <model> <tag>\n")
		os.Exit(1)
	}
	modelName := args[0]
	tag := strings.ToLower(args[1])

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

	// Check if already tagged
	for _, t := range entry.Tags {
		if t == tag {
			fmt.Printf("tagged '%s' with '%s'\n", modelName, tag)
			return
		}
	}

	entry.Tags = append(entry.Tags, tag)
	saveRegistry(entries)
	fmt.Printf("tagged '%s' with '%s'\n", modelName, tag)
}

func cmdUntag(args []string) {
	if len(args) < 2 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe untag <model> <tag>\n")
		os.Exit(1)
	}
	modelName := args[0]
	tag := strings.ToLower(args[1])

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

	found := false
	var newTags []string
	for _, t := range entry.Tags {
		if t == tag {
			found = true
		} else {
			newTags = append(newTags, t)
		}
	}

	if !found {
		fmt.Fprintf(os.Stderr, "error: tag not found\n")
		os.Exit(1)
	}

	entry.Tags = newTags
	saveRegistry(entries)
	fmt.Printf("removed tag '%s' from '%s'\n", tag, modelName)
}

func cmdSearch(args []string) {
	flags := parseFlags(args)
	tagFilter := flags["tag"]
	nameFilter := flags["name"]

	entries, err := loadRegistry()
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	var results []string
	for _, e := range entries {
		if nameFilter != "" {
			if !strings.Contains(strings.ToLower(e.Name), strings.ToLower(nameFilter)) {
				continue
			}
		}
		if tagFilter != "" {
			hasTag := false
			for _, t := range e.Tags {
				if t == tagFilter {
					hasTag = true
					break
				}
			}
			if !hasTag {
				continue
			}
		}
		results = append(results, e.Name)
	}

	sort.Strings(results)
	for _, name := range results {
		fmt.Println(name)
	}
}
EOF

# === Step 2: Register new commands in main.go ===
awk '/case "version":/{print "\tcase \"tag\":"; print "\t\tcmdTag(args)"; print "\tcase \"untag\":"; print "\t\tcmdUntag(args)"; print "\tcase \"search\":"; print "\t\tcmdSearch(args)"}1' main.go > main.go.tmp && mv main.go.tmp main.go

# === Step 3: Build ===
go build -o /usr/local/bin/mlpipe . 2>&1
