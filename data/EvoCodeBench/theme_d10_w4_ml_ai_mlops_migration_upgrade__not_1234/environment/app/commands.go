package main

import (
	"fmt"
	"os"
	"path/filepath"
)

func cmdValidate(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe validate <model>\n")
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

	errors := validateModel(entry.Path)
	if len(errors) == 0 {
		fmt.Printf("Model '%s' is valid.\n", name)
	} else {
		fmt.Printf("Model '%s' has %d validation error(s):\n", name, len(errors))
		for i, e := range errors {
			fmt.Printf("  %d. %s\n", i+1, e)
		}
		os.Exit(1)
	}
}

func validateModel(modelDir string) []string {
	var errors []string

	metaPath := filepath.Join(modelDir, "model.meta")
	if _, err := os.Stat(metaPath); err != nil {
		errors = append(errors, "missing model.meta")
	} else {
		meta, err := loadModelMeta(modelDir)
		if err != nil {
			errors = append(errors, fmt.Sprintf("cannot parse model.meta: %v", err))
		} else {
			if meta["name"] == "" {
				errors = append(errors, "model.meta: missing 'name' field")
			}
			if meta["type"] == "" {
				errors = append(errors, "model.meta: missing 'type' field")
			}
			if meta["features"] == "" {
				errors = append(errors, "model.meta: missing 'features' field")
			}
			if meta["outputs"] == "" {
				errors = append(errors, "model.meta: missing 'outputs' field")
			}
		}
	}

	weightsPath := filepath.Join(modelDir, "weights.bin")
	if _, err := os.Stat(weightsPath); err != nil {
		errors = append(errors, "missing weights.bin")
	} else {
		_, err := loadWeights(modelDir)
		if err != nil {
			errors = append(errors, fmt.Sprintf("cannot parse weights.bin: %v", err))
		}
	}

	cfgPath := filepath.Join(modelDir, "pipeline.cfg")
	if _, err := os.Stat(cfgPath); err != nil {
		errors = append(errors, "missing pipeline.cfg")
	} else {
		_, err := loadPipelineConfig(modelDir)
		if err != nil {
			errors = append(errors, fmt.Sprintf("cannot parse pipeline.cfg: %v", err))
		}
	}

	return errors
}

func cmdExport(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "usage: mlpipe export <model> --output <dir>\n")
		os.Exit(1)
	}
	name := args[0]
	flags := parseFlags(args[1:])

	outputDir := flags["output"]
	if outputDir == "" {
		fmt.Fprintf(os.Stderr, "error: --output is required\n")
		os.Exit(1)
	}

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

	if err := os.MkdirAll(outputDir, 0755); err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(1)
	}

	files := []string{"model.meta", "weights.bin", "pipeline.cfg"}
	for _, file := range files {
		src := filepath.Join(entry.Path, file)
		dst := filepath.Join(outputDir, file)
		data, err := os.ReadFile(src)
		if err != nil {
			fmt.Fprintf(os.Stderr, "error reading %s: %v\n", file, err)
			os.Exit(1)
		}
		if err := os.WriteFile(dst, data, 0644); err != nil {
			fmt.Fprintf(os.Stderr, "error writing %s: %v\n", file, err)
			os.Exit(1)
		}
	}
	fmt.Printf("Model '%s' exported to %s\n", name, outputDir)
}
