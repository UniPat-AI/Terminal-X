#!/bin/bash
set -e
cd /app

# === Step 1: Create checkpoint.go ===
cat > checkpoint.go << 'EOF'
package main

import (
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"time"
)

func cmdCheckpoint(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe checkpoint <model> [--name <name>]\n")
		os.Exit(1)
	}

	modelName := args[0]
	flags := parseFlags(args[1:])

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

	if _, err := os.Stat(entry.Path); os.IsNotExist(err) {
		fmt.Fprintf(os.Stderr, "error: model directory not found: %s\n", entry.Path)
		os.Exit(1)
	}

	cpName := flags["name"]
	if cpName == "" {
		cpName = "cp-" + time.Now().Format("20060102-150405")
	}

	cpDir := filepath.Join(entry.Path, ".checkpoints", cpName)
	if _, err := os.Stat(cpDir); err == nil {
		fmt.Fprintf(os.Stderr, "error: checkpoint already exists: '%s'\n", cpName)
		os.Exit(1)
	}

	if err := os.MkdirAll(cpDir, 0755); err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	files := []string{"weights.bin", "model.meta", "pipeline.cfg"}
	for _, f := range files {
		src := filepath.Join(entry.Path, f)
		dst := filepath.Join(cpDir, f)
		if _, err := os.Stat(src); err == nil {
			copyFile(src, dst)
		}
	}

	fmt.Printf("checkpoint '%s' created for '%s'\n", cpName, modelName)
}

func cmdCheckpoints(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe checkpoints <model>\n")
		os.Exit(1)
	}

	modelName := args[0]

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

	cpBaseDir := filepath.Join(entry.Path, ".checkpoints")
	dirEntries, err := os.ReadDir(cpBaseDir)
	if err != nil || len(dirEntries) == 0 {
		fmt.Println("no checkpoints")
		return
	}

	type cpInfo struct {
		Name    string
		ModTime time.Time
	}

	var checkpoints []cpInfo
	for _, de := range dirEntries {
		if !de.IsDir() {
			continue
		}
		info, err := de.Info()
		if err != nil {
			continue
		}
		checkpoints = append(checkpoints, cpInfo{
			Name:    de.Name(),
			ModTime: info.ModTime(),
		})
	}

	if len(checkpoints) == 0 {
		fmt.Println("no checkpoints")
		return
	}

	sort.Slice(checkpoints, func(i, j int) bool {
		return checkpoints[i].ModTime.Before(checkpoints[j].ModTime)
	})

	for _, cp := range checkpoints {
		fmt.Printf("%s  %s\n", cp.Name, cp.ModTime.Format("2006-01-02 15:04:05"))
	}
}

func cmdRollback(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe rollback <model> --to <checkpoint>\n")
		os.Exit(1)
	}

	modelName := args[0]
	flags := parseFlags(args[1:])
	cpName := flags["to"]

	if cpName == "" {
		fmt.Fprintf(os.Stderr, "error: --to is required\n")
		os.Exit(1)
	}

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

	cpDir := filepath.Join(entry.Path, ".checkpoints", cpName)
	if _, err := os.Stat(cpDir); os.IsNotExist(err) {
		fmt.Fprintf(os.Stderr, "error: checkpoint not found: '%s'\n", cpName)
		os.Exit(1)
	}

	files := []string{"weights.bin", "model.meta", "pipeline.cfg"}
	for _, f := range files {
		src := filepath.Join(cpDir, f)
		dst := filepath.Join(entry.Path, f)
		if _, err := os.Stat(src); err == nil {
			copyFile(src, dst)
		}
	}

	fmt.Printf("rolled back '%s' to checkpoint '%s'\n", modelName, cpName)
}

func countCheckpoints(modelDir string) int {
	cpDir := filepath.Join(modelDir, ".checkpoints")
	entries, err := os.ReadDir(cpDir)
	if err != nil {
		return 0
	}
	count := 0
	for _, e := range entries {
		if e.IsDir() {
			count++
		}
	}
	return count
}
EOF

# === Step 2: Rewrite info_cmd.go to include checkpoint count ===
cat > info_cmd.go << 'EOF'
package main

import (
	"fmt"
	"os"
)

func cmdInfo(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe info <model>\n")
		os.Exit(1)
	}
	name := args[0]
	entries, err := loadRegistry()
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}
	entry := findEntry(entries, name)
	if entry == nil {
		fmt.Fprintf(os.Stderr, "error: model '%s' not found\n", name)
		os.Exit(1)
	}

	if _, err := os.Stat(entry.Path); os.IsNotExist(err) {
		fmt.Fprintf(os.Stderr, "error: model directory not found: %s\n", entry.Path)
		os.Exit(1)
	}

	meta, err := loadModelMeta(entry.Path)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error loading metadata: %v\n", err)
		os.Exit(1)
	}

	fmt.Printf("Name:        %s\n", meta["name"])
	fmt.Printf("Type:        %s\n", meta["type"])
	fmt.Printf("Version:     %s\n", meta["version"])
	fmt.Printf("Created:     %s\n", meta["created"])
	fmt.Printf("Description: %s\n", meta["description"])
	fmt.Printf("Features:    %s\n", meta["features"])
	fmt.Printf("Outputs:     %s\n", meta["outputs"])
	fmt.Printf("Path:        %s\n", entry.Path)

	weights, werr := loadWeights(entry.Path)
	if werr == nil {
		fmt.Printf("Format:      v%d\n", weights.Version)
		if weights.Version >= 2 {
			activations := []string{"none", "sigmoid", "relu", "tanh"}
			if int(weights.Activation) < len(activations) {
				fmt.Printf("Activation:  %s\n", activations[weights.Activation])
			}
		}
	}

	cpCount := countCheckpoints(entry.Path)
	fmt.Printf("Checkpoints: %d\n", cpCount)
}
EOF

# === Step 3: Register new commands in main.go ===
awk '/case "version":/{print "\tcase \"checkpoint\":"; print "\t\tcmdCheckpoint(args)"; print "\tcase \"checkpoints\":"; print "\t\tcmdCheckpoints(args)"; print "\tcase \"rollback\":"; print "\t\tcmdRollback(args)"}1' main.go > main.go.tmp && mv main.go.tmp main.go

# === Step 4: Build ===
go build -o /usr/local/bin/mlpipe . 2>&1
