#!/bin/bash
set -e
cd /app

########################################
# config.go - Add PreBuild/PostBuild arrays to Target
########################################
cat > config.go << 'GOEOF'
package main

import (
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/BurntSushi/toml"
)

type PipelineConfig struct {
	Pipeline  PipelineMeta      `toml:"pipeline"`
	Targets   []Target          `toml:"targets"`
	Variables map[string]string `toml:"variables"`
}

type PipelineMeta struct {
	Name    string   `toml:"name"`
	Imports []string `toml:"imports"`
}

type Target struct {
	Name         string            `toml:"name"`
	Command      string            `toml:"command"`
	Dependencies []string          `toml:"dependencies"`
	Inputs       []string          `toml:"inputs"`
	Outputs      []string          `toml:"outputs"`
	Env          map[string]string `toml:"env"`
	Timeout      int               `toml:"timeout"`
	PreBuild     []string          `toml:"pre_build"`
	PostBuild    []string          `toml:"post_build"`
}

var varRegex = regexp.MustCompile(`\$\{([A-Za-z_][A-Za-z0-9_]*)\}`)

func expandVars(s string, vars map[string]string) (string, error) {
	var missingVars []string
	result := varRegex.ReplaceAllStringFunc(s, func(match string) string {
		sub := varRegex.FindStringSubmatch(match)
		if len(sub) < 2 {
			return match
		}
		name := sub[1]
		if val, ok := vars[name]; ok {
			return val
		}
		missingVars = append(missingVars, name)
		return match
	})
	if len(missingVars) > 0 {
		return "", fmt.Errorf("unresolved variable(s): %s", strings.Join(missingVars, ", "))
	}
	return result, nil
}

func expandTargetVars(t *Target, vars map[string]string) error {
	var err error
	t.Command, err = expandVars(t.Command, vars)
	if err != nil {
		return fmt.Errorf("target %q command: %w", t.Name, err)
	}
	for i, inp := range t.Inputs {
		t.Inputs[i], err = expandVars(inp, vars)
		if err != nil {
			return fmt.Errorf("target %q input: %w", t.Name, err)
		}
	}
	for i, out := range t.Outputs {
		t.Outputs[i], err = expandVars(out, vars)
		if err != nil {
			return fmt.Errorf("target %q output: %w", t.Name, err)
		}
	}
	for i, hook := range t.PreBuild {
		t.PreBuild[i], err = expandVars(hook, vars)
		if err != nil {
			return fmt.Errorf("target %q pre_build[%d]: %w", t.Name, i, err)
		}
	}
	for i, hook := range t.PostBuild {
		t.PostBuild[i], err = expandVars(hook, vars)
		if err != nil {
			return fmt.Errorf("target %q post_build[%d]: %w", t.Name, i, err)
		}
	}
	return nil
}

type MergedConfig struct {
	PipelineName string
	Targets      []Target
	Variables    map[string]string
	ConfigDir    string
}

func LoadConfig(path string) (*PipelineConfig, string, error) {
	absPath, err := filepath.Abs(path)
	if err != nil {
		return nil, "", fmt.Errorf("resolving config path: %w", err)
	}

	data, err := os.ReadFile(absPath)
	if err != nil {
		return nil, "", fmt.Errorf("reading config: %w", err)
	}

	var cfg PipelineConfig
	if err := toml.Unmarshal(data, &cfg); err != nil {
		return nil, "", fmt.Errorf("parsing config: %w", err)
	}

	configDir := filepath.Dir(absPath)

	for i := range cfg.Targets {
		if cfg.Targets[i].Timeout <= 0 {
			cfg.Targets[i].Timeout = 300
		}
		if cfg.Targets[i].Dependencies == nil {
			cfg.Targets[i].Dependencies = []string{}
		}
		if cfg.Targets[i].Inputs == nil {
			cfg.Targets[i].Inputs = []string{}
		}
		if cfg.Targets[i].Outputs == nil {
			cfg.Targets[i].Outputs = []string{}
		}
		if cfg.Targets[i].Env == nil {
			cfg.Targets[i].Env = map[string]string{}
		}
		if cfg.Targets[i].PreBuild == nil {
			cfg.Targets[i].PreBuild = []string{}
		}
		if cfg.Targets[i].PostBuild == nil {
			cfg.Targets[i].PostBuild = []string{}
		}
	}

	if cfg.Variables == nil {
		cfg.Variables = map[string]string{}
	}

	return &cfg, configDir, nil
}

func LoadMergedConfig(path string, cliVars map[string]string) (*MergedConfig, error) {
	absPath, err := filepath.Abs(path)
	if err != nil {
		return nil, fmt.Errorf("resolving config path: %w", err)
	}

	inStack := make(map[string]bool)
	processed := make(map[string]bool)
	allTargets := []Target{}
	allVars := map[string]string{}
	seenTargetNames := map[string]string{}
	var pipelineName string

	var loadRecursive func(filePath string, isRoot bool) error
	loadRecursive = func(filePath string, isRoot bool) error {
		absFile, err := filepath.Abs(filePath)
		if err != nil {
			return fmt.Errorf("resolving path %q: %w", filePath, err)
		}

		if inStack[absFile] {
			return fmt.Errorf("circular import detected: %s", absFile)
		}
		if processed[absFile] {
			return nil
		}
		inStack[absFile] = true

		cfg, configDir, err := LoadConfig(absFile)
		if err != nil {
			return err
		}

		if isRoot {
			pipelineName = cfg.Pipeline.Name
		}

		for k, v := range cfg.Variables {
			if _, exists := allVars[k]; !exists {
				allVars[k] = v
			}
		}

		for _, imp := range cfg.Pipeline.Imports {
			expandedImp, err := expandVars(imp, mergeVarMaps(cliVars, allVars))
			if err != nil {
				return fmt.Errorf("expanding import path %q: %w", imp, err)
			}
			impPath := expandedImp
			if !filepath.IsAbs(impPath) {
				impPath = filepath.Join(configDir, impPath)
			}
			if err := loadRecursive(impPath, false); err != nil {
				return err
			}
		}

		for _, t := range cfg.Targets {
			if existingFile, exists := seenTargetNames[t.Name]; exists {
				return fmt.Errorf("duplicate target %q: defined in both %s and %s", t.Name, existingFile, absFile)
			}
			seenTargetNames[t.Name] = absFile
			allTargets = append(allTargets, t)
		}

		inStack[absFile] = false
		processed[absFile] = true
		return nil
	}

	if err := loadRecursive(absPath, true); err != nil {
		return nil, err
	}

	finalVars := mergeVarMaps(cliVars, allVars)

	for i := range allTargets {
		if err := expandTargetVars(&allTargets[i], finalVars); err != nil {
			return nil, err
		}
	}

	configDir := filepath.Dir(absPath)
	return &MergedConfig{
		PipelineName: pipelineName,
		Targets:      allTargets,
		Variables:    finalVars,
		ConfigDir:    configDir,
	}, nil
}

func mergeVarMaps(high, low map[string]string) map[string]string {
	result := make(map[string]string)
	for k, v := range low {
		result[k] = v
	}
	for k, v := range high {
		result[k] = v
	}
	return result
}
GOEOF

########################################
# cache.go - Update ComputeKey to include hooks, deps, outputs
########################################
cat > cache.go << 'GOEOF'
package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"time"
)

type Cache struct {
	dir string
}

type CacheEntry struct {
	Key       string   `json:"key"`
	Target    string   `json:"target"`
	Timestamp string   `json:"timestamp"`
	Outputs   []string `json:"outputs"`
}

func NewCache(configDir string) *Cache {
	return &Cache{
		dir: filepath.Join(configDir, ".buildctl-cache"),
	}
}

func (c *Cache) ComputeKey(target *Target, configDir string) string {
	h := sha256.New()

	// Command
	h.Write([]byte(target.Command))
	h.Write([]byte{0})

	// Pre-build hook chain (order matters)
	for _, hook := range target.PreBuild {
		h.Write([]byte(hook))
		h.Write([]byte{0})
	}
	h.Write([]byte{1}) // separator between pre and post

	// Post-build hook chain (order matters)
	for _, hook := range target.PostBuild {
		h.Write([]byte(hook))
		h.Write([]byte{0})
	}
	h.Write([]byte{2}) // separator

	// Sorted env vars
	var envKeys []string
	for k := range target.Env {
		envKeys = append(envKeys, k)
	}
	sort.Strings(envKeys)
	for _, k := range envKeys {
		h.Write([]byte(fmt.Sprintf("%s=%s", k, target.Env[k])))
		h.Write([]byte{0})
	}

	// Sorted dependency names
	deps := make([]string, len(target.Dependencies))
	copy(deps, target.Dependencies)
	sort.Strings(deps)
	for _, dep := range deps {
		h.Write([]byte(dep))
		h.Write([]byte{0})
	}

	// Sorted output paths
	outputs := make([]string, len(target.Outputs))
	copy(outputs, target.Outputs)
	sort.Strings(outputs)
	for _, out := range outputs {
		h.Write([]byte(out))
		h.Write([]byte{0})
	}

	// Sorted input file contents
	inputs := make([]string, len(target.Inputs))
	copy(inputs, target.Inputs)
	sort.Strings(inputs)
	for _, inp := range inputs {
		fullPath := filepath.Join(configDir, inp)
		data, err := os.ReadFile(fullPath)
		if err != nil {
			emptyHash := sha256.Sum256([]byte{})
			h.Write(emptyHash[:])
		} else {
			fileHash := sha256.Sum256(data)
			h.Write(fileHash[:])
		}
	}

	return hex.EncodeToString(h.Sum(nil))
}

func (c *Cache) Get(key string) (*CacheEntry, bool) {
	path := filepath.Join(c.dir, key+".json")
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, false
	}
	var entry CacheEntry
	if err := json.Unmarshal(data, &entry); err != nil {
		return nil, false
	}
	return &entry, true
}

func (c *Cache) Put(key, targetName string, outputs []string) error {
	if err := os.MkdirAll(c.dir, 0755); err != nil {
		return err
	}
	entry := CacheEntry{
		Key:       key,
		Target:    targetName,
		Timestamp: time.Now().UTC().Format(time.RFC3339),
		Outputs:   outputs,
	}
	data, err := json.MarshalIndent(entry, "", "  ")
	if err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(c.dir, key+".json"), data, 0644)
}

func (c *Cache) Clean() error {
	return os.RemoveAll(c.dir)
}

type CacheStatusEntry struct {
	Name     string `json:"name"`
	Cached   bool   `json:"cached"`
	CacheKey string `json:"cache_key,omitempty"`
	CachedAt string `json:"cached_at,omitempty"`
}

func (c *Cache) StatusForTargets(targets []Target, configDir string) []CacheStatusEntry {
	var result []CacheStatusEntry
	for i := range targets {
		t := &targets[i]
		key := c.ComputeKey(t, configDir)
		entry, cached := c.Get(key)
		cse := CacheStatusEntry{
			Name:   t.Name,
			Cached: cached,
		}
		if cached {
			cse.CacheKey = entry.Key
			cse.CachedAt = entry.Timestamp
		}
		result = append(result, cse)
	}
	return result
}
GOEOF

########################################
# executor.go - Hook chains with env forwarding + shared deadline
########################################
cat > executor.go << 'GOEOF'
package main

import (
	"bufio"
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"time"
)

type Executor struct {
	dag       *DAG
	cache     *Cache
	configDir string
	parallel  int
	noCache   bool
}

type TargetResult struct {
	Name       string `json:"name"`
	Status     string `json:"status"`
	Cached     bool   `json:"cached"`
	DurationMs int64  `json:"duration_ms"`
	CacheKey   string `json:"cache_key"`
}

func NewExecutor(dag *DAG, cache *Cache, configDir string, parallel int, noCache bool) *Executor {
	if parallel <= 0 {
		parallel = runtime.NumCPU()
	}
	return &Executor{
		dag:       dag,
		cache:     cache,
		configDir: configDir,
		parallel:  parallel,
		noCache:   noCache,
	}
}

func (e *Executor) Execute(targets []string) []TargetResult {
	results := make(map[string]*TargetResult)
	var mu sync.Mutex

	done := make(map[string]chan struct{})
	for _, name := range targets {
		done[name] = make(chan struct{})
	}

	sem := make(chan struct{}, e.parallel)
	var wg sync.WaitGroup

	for _, tName := range targets {
		wg.Add(1)
		go func(name string) {
			defer wg.Done()
			defer close(done[name])

			target := e.dag.GetTarget(name)

			for _, dep := range target.Dependencies {
				if ch, ok := done[dep]; ok {
					<-ch
				}
			}

			mu.Lock()
			skip := false
			for _, dep := range target.Dependencies {
				if r, ok := results[dep]; ok {
					if r.Status == "failed" || r.Status == "skipped" {
						skip = true
						break
					}
				}
			}
			mu.Unlock()

			if skip {
				mu.Lock()
				results[name] = &TargetResult{
					Name:   name,
					Status: "skipped",
				}
				mu.Unlock()
				return
			}

			sem <- struct{}{}
			defer func() { <-sem }()

			cacheKey := e.cache.ComputeKey(target, e.configDir)

			if !e.noCache {
				if _, ok := e.cache.Get(cacheKey); ok {
					mu.Lock()
					results[name] = &TargetResult{
						Name:       name,
						Status:     "cached",
						Cached:     true,
						DurationMs: 0,
						CacheKey:   cacheKey,
					}
					mu.Unlock()
					return
				}
			}

			start := time.Now()
			err := e.executeTarget(target)
			dur := time.Since(start)

			if err != nil {
				mu.Lock()
				results[name] = &TargetResult{
					Name:       name,
					Status:     "failed",
					DurationMs: dur.Milliseconds(),
					CacheKey:   cacheKey,
				}
				mu.Unlock()
				fmt.Fprintf(os.Stderr, "FAIL %s: %s\n", name, err)
			} else {
				_ = e.cache.Put(cacheKey, name, target.Outputs)
				mu.Lock()
				results[name] = &TargetResult{
					Name:       name,
					Status:     "built",
					DurationMs: dur.Milliseconds(),
					CacheKey:   cacheKey,
				}
				mu.Unlock()
			}
		}(tName)
	}

	wg.Wait()

	var ordered []TargetResult
	for _, name := range targets {
		if r, ok := results[name]; ok {
			ordered = append(ordered, *r)
		}
	}
	return ordered
}

const envExportPrefix = "BUILDCTL_ENV:"

var envKeyRegex = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*$`)

func parseEnvExports(output []byte) map[string]string {
	exports := make(map[string]string)
	scanner := bufio.NewScanner(bytes.NewReader(output))
	for scanner.Scan() {
		line := scanner.Text()
		if strings.HasPrefix(line, envExportPrefix) {
			kv := strings.TrimPrefix(line, envExportPrefix)
			idx := strings.Index(kv, "=")
			if idx > 0 {
				key := kv[:idx]
				val := kv[idx+1:]
				if envKeyRegex.MatchString(key) {
					exports[key] = val
				}
			}
		}
	}
	return exports
}

func (e *Executor) executeTarget(target *Target) error {
	deadline := time.Now().Add(time.Duration(target.Timeout) * time.Second)
	ctx, cancel := context.WithDeadline(context.Background(), deadline)
	defer cancel()

	baseEnv := os.Environ()
	for k, v := range target.Env {
		baseEnv = append(baseEnv, fmt.Sprintf("%s=%s", k, v))
	}

	// Run pre_build hook chain, accumulating env exports
	preBuildEnv := make(map[string]string)
	for i, hook := range target.PreBuild {
		env := appendEnvMap(baseEnv, preBuildEnv)
		stdout, err := e.runCommandCapture(ctx, hook, env)
		if err != nil {
			if ctx.Err() != nil {
				return fmt.Errorf("timeout after %ds", target.Timeout)
			}
			return fmt.Errorf("pre_build[%d] failed: %w", i, err)
		}
		for k, v := range parseEnvExports(stdout) {
			preBuildEnv[k] = v
		}
	}

	// Run main command with base env + pre_build exports
	mainEnv := appendEnvMap(baseEnv, preBuildEnv)
	if err := e.runCommand(ctx, target.Command, mainEnv); err != nil {
		if ctx.Err() != nil {
			return fmt.Errorf("timeout after %ds", target.Timeout)
		}
		return fmt.Errorf("command failed: %v", err)
	}

	// Run post_build hook chain (starts from base env, NOT pre_build exports)
	postBuildEnv := make(map[string]string)
	for i, hook := range target.PostBuild {
		env := appendEnvMap(baseEnv, postBuildEnv)
		stdout, err := e.runCommandCapture(ctx, hook, env)
		if err != nil {
			if ctx.Err() != nil {
				return fmt.Errorf("timeout after %ds", target.Timeout)
			}
			return fmt.Errorf("post_build[%d] failed: %w", i, err)
		}
		for k, v := range parseEnvExports(stdout) {
			postBuildEnv[k] = v
		}
	}

	return nil
}

func appendEnvMap(base []string, extra map[string]string) []string {
	result := make([]string, 0, len(base)+len(extra))
	for _, entry := range base {
		eqIdx := strings.Index(entry, "=")
		if eqIdx >= 0 {
			key := entry[:eqIdx]
			if _, overridden := extra[key]; overridden {
				continue
			}
		}
		result = append(result, entry)
	}
	for k, v := range extra {
		result = append(result, fmt.Sprintf("%s=%s", k, v))
	}
	return result
}

func (e *Executor) runCommand(ctx context.Context, command string, env []string) error {
	cmd := exec.CommandContext(ctx, "sh", "-c", command)
	cmd.Dir = e.configDir
	cmd.Env = env

	var stderr bytes.Buffer
	var stdout bytes.Buffer
	cmd.Stderr = &stderr
	cmd.Stdout = &stdout

	err := cmd.Run()
	if err != nil {
		stderrStr := stderr.String()
		if stderrStr != "" {
			return fmt.Errorf("%v\n%s", err, stderrStr)
		}
		return err
	}

	return nil
}

func (e *Executor) runCommandCapture(ctx context.Context, command string, env []string) ([]byte, error) {
	cmd := exec.CommandContext(ctx, "sh", "-c", command)
	cmd.Dir = e.configDir
	cmd.Env = env

	var stderr bytes.Buffer
	var stdout bytes.Buffer
	cmd.Stderr = &stderr
	cmd.Stdout = &stdout

	err := cmd.Run()
	if err != nil {
		stderrStr := stderr.String()
		if stderrStr != "" {
			return nil, fmt.Errorf("%v\n%s", err, stderrStr)
		}
		return nil, err
	}

	return stdout.Bytes(), nil
}
GOEOF

########################################
# Build the binary
########################################
go build -o buildctl .
