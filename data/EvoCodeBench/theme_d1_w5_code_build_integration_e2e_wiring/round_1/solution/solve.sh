#!/bin/bash
set -e
cd /app

########################################
# config.go - TOML config parsing
########################################
cat > config.go << 'GOEOF'
package main

import (
	"fmt"
	"os"
	"path/filepath"

	"github.com/BurntSushi/toml"
)

type PipelineConfig struct {
	Pipeline PipelineMeta `toml:"pipeline"`
	Targets  []Target     `toml:"targets"`
}

type PipelineMeta struct {
	Name string `toml:"name"`
}

type Target struct {
	Name         string            `toml:"name"`
	Command      string            `toml:"command"`
	Dependencies []string          `toml:"dependencies"`
	Inputs       []string          `toml:"inputs"`
	Outputs      []string          `toml:"outputs"`
	Env          map[string]string `toml:"env"`
	Timeout      int               `toml:"timeout"`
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
	}

	return &cfg, configDir, nil
}
GOEOF

########################################
# graph.go - DAG, cycle detection, topo sort
########################################
cat > graph.go << 'GOEOF'
package main

import (
	"fmt"
	"strings"
)

type DAG struct {
	targets map[string]*Target
	order   []string
	deps    map[string][]string
	rdeps   map[string][]string
}

func NewDAG(targets []Target) (*DAG, error) {
	d := &DAG{
		targets: make(map[string]*Target),
		deps:    make(map[string][]string),
		rdeps:   make(map[string][]string),
	}

	for i := range targets {
		t := &targets[i]
		if _, exists := d.targets[t.Name]; exists {
			return nil, fmt.Errorf("duplicate target: %s", t.Name)
		}
		d.targets[t.Name] = t
		d.order = append(d.order, t.Name)
	}

	for _, t := range targets {
		d.deps[t.Name] = t.Dependencies
		for _, dep := range t.Dependencies {
			if _, exists := d.targets[dep]; !exists {
				return nil, fmt.Errorf("target %q depends on missing target %q", t.Name, dep)
			}
			d.rdeps[dep] = append(d.rdeps[dep], t.Name)
		}
	}

	return d, nil
}

func (d *DAG) DetectCycle() ([]string, bool) {
	visited := make(map[string]bool)
	inStack := make(map[string]bool)
	var stack []string

	var dfs func(node string) []string
	dfs = func(node string) []string {
		visited[node] = true
		inStack[node] = true
		stack = append(stack, node)

		for _, dep := range d.deps[node] {
			if !visited[dep] {
				if cycle := dfs(dep); cycle != nil {
					return cycle
				}
			} else if inStack[dep] {
				var cycle []string
				found := false
				for _, s := range stack {
					if s == dep {
						found = true
					}
					if found {
						cycle = append(cycle, s)
					}
				}
				cycle = append(cycle, dep)
				return cycle
			}
		}

		stack = stack[:len(stack)-1]
		inStack[node] = false
		return nil
	}

	for _, name := range d.order {
		if !visited[name] {
			if cycle := dfs(name); cycle != nil {
				return cycle, true
			}
		}
	}

	return nil, false
}

func (d *DAG) TopologicalSort() ([]string, error) {
	if cycle, found := d.DetectCycle(); found {
		return nil, fmt.Errorf("cycle detected: %s", strings.Join(cycle, " -> "))
	}

	inDegree := make(map[string]int)
	for name := range d.targets {
		inDegree[name] = len(d.deps[name])
	}

	var queue []string
	for _, name := range d.order {
		if inDegree[name] == 0 {
			queue = append(queue, name)
		}
	}

	var result []string
	for len(queue) > 0 {
		node := queue[0]
		queue = queue[1:]
		result = append(result, node)

		for _, rdep := range d.rdeps[node] {
			inDegree[rdep]--
			if inDegree[rdep] == 0 {
				queue = append(queue, rdep)
			}
		}
	}

	return result, nil
}

func (d *DAG) TransitiveDeps(target string) map[string]bool {
	result := make(map[string]bool)
	var visit func(name string)
	visit = func(name string) {
		for _, dep := range d.deps[name] {
			if !result[dep] {
				result[dep] = true
				visit(dep)
			}
		}
	}
	visit(target)
	return result
}

func (d *DAG) FilterToTargets(names []string) ([]string, error) {
	needed := make(map[string]bool)
	for _, name := range names {
		if _, exists := d.targets[name]; !exists {
			return nil, fmt.Errorf("unknown target: %s", name)
		}
		needed[name] = true
		for dep := range d.TransitiveDeps(name) {
			needed[dep] = true
		}
	}

	order, err := d.TopologicalSort()
	if err != nil {
		return nil, err
	}

	var result []string
	for _, name := range order {
		if needed[name] {
			result = append(result, name)
		}
	}
	return result, nil
}

func (d *DAG) GetTarget(name string) *Target {
	return d.targets[name]
}

func (d *DAG) ToDOT(pipelineName string) string {
	var sb strings.Builder
	sb.WriteString(fmt.Sprintf("digraph %q {\n", pipelineName))

	for _, name := range d.order {
		deps := d.deps[name]
		if len(deps) == 0 {
			sb.WriteString(fmt.Sprintf("  %q;\n", name))
		} else {
			for _, dep := range deps {
				sb.WriteString(fmt.Sprintf("  %q -> %q;\n", name, dep))
			}
		}
	}

	sb.WriteString("}\n")
	return sb.String()
}
GOEOF

########################################
# cache.go - Content-addressable cache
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

	h.Write([]byte(target.Command))
	h.Write([]byte{0})

	var envKeys []string
	for k := range target.Env {
		envKeys = append(envKeys, k)
	}
	sort.Strings(envKeys)
	for _, k := range envKeys {
		h.Write([]byte(fmt.Sprintf("%s=%s", k, target.Env[k])))
		h.Write([]byte{0})
	}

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
# executor.go - Parallel build executor
########################################
cat > executor.go << 'GOEOF'
package main

import (
	"bytes"
	"context"
	"fmt"
	"os"
	"os/exec"
	"runtime"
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

func (e *Executor) executeTarget(target *Target) error {
	ctx, cancel := context.WithTimeout(context.Background(), time.Duration(target.Timeout)*time.Second)
	defer cancel()

	cmd := exec.CommandContext(ctx, "sh", "-c", target.Command)
	cmd.Dir = e.configDir

	env := os.Environ()
	for k, v := range target.Env {
		env = append(env, fmt.Sprintf("%s=%s", k, v))
	}
	cmd.Env = env

	var stderr bytes.Buffer
	var stdout bytes.Buffer
	cmd.Stderr = &stderr
	cmd.Stdout = &stdout

	err := cmd.Run()
	if err != nil {
		if ctx.Err() == context.DeadlineExceeded {
			return fmt.Errorf("timeout after %ds", target.Timeout)
		}
		stderrStr := stderr.String()
		if stderrStr != "" {
			return fmt.Errorf("command failed: %v\n%s", err, stderrStr)
		}
		return fmt.Errorf("command failed: %v", err)
	}

	return nil
}
GOEOF

########################################
# main.go - CLI entry point
########################################
cat > main.go << 'GOEOF'
package main

import (
	"encoding/json"
	"flag"
	"fmt"
	"os"
	"strings"
)

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintf(os.Stderr, "Usage: buildctl <command> [flags]\nCommands: build, graph, clean, status\n")
		os.Exit(1)
	}

	cmd := os.Args[1]
	args := os.Args[2:]

	switch cmd {
	case "build":
		cmdBuild(args)
	case "graph":
		cmdGraph(args)
	case "clean":
		cmdClean(args)
	case "status":
		cmdStatus(args)
	default:
		fmt.Fprintf(os.Stderr, "Unknown command: %s\n", cmd)
		os.Exit(1)
	}
}

type Report struct {
	Pipeline string         `json:"pipeline"`
	Targets  []TargetResult `json:"targets"`
	Summary  ReportSummary  `json:"summary"`
}

type ReportSummary struct {
	Total      int   `json:"total"`
	Built      int   `json:"built"`
	Cached     int   `json:"cached"`
	Failed     int   `json:"failed"`
	Skipped    int   `json:"skipped"`
	DurationMs int64 `json:"duration_ms"`
}

func makeReport(pipelineName string, results []TargetResult) Report {
	summary := ReportSummary{Total: len(results)}
	var totalDur int64
	for _, r := range results {
		totalDur += r.DurationMs
		switch r.Status {
		case "built":
			summary.Built++
		case "cached":
			summary.Cached++
		case "failed":
			summary.Failed++
		case "skipped":
			summary.Skipped++
		}
	}
	summary.DurationMs = totalDur
	return Report{
		Pipeline: pipelineName,
		Targets:  results,
		Summary:  summary,
	}
}

func cmdBuild(args []string) {
	fs := flag.NewFlagSet("build", flag.ContinueOnError)
	configPath := fs.String("config", "", "path to pipeline config file")
	targetsStr := fs.String("targets", "", "comma-separated list of targets")
	parallel := fs.Int("parallel", 0, "max parallel executions (default: num CPUs)")
	noCache := fs.Bool("no-cache", false, "skip cache lookups")
	reportPath := fs.String("report", "", "write JSON report to file")

	if err := fs.Parse(args); err != nil {
		os.Exit(1)
	}

	if *configPath == "" {
		fmt.Fprintf(os.Stderr, "Error: --config is required\n")
		os.Exit(1)
	}

	cfg, configDir, err := LoadConfig(*configPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %s\n", err)
		os.Exit(1)
	}

	dag, err := NewDAG(cfg.Targets)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %s\n", err)
		os.Exit(1)
	}

	var targetNames []string
	if *targetsStr != "" {
		parts := strings.Split(*targetsStr, ",")
		for _, p := range parts {
			p = strings.TrimSpace(p)
			if p != "" {
				targetNames = append(targetNames, p)
			}
		}
		targetNames, err = dag.FilterToTargets(targetNames)
		if err != nil {
			fmt.Fprintf(os.Stderr, "Error: %s\n", err)
			os.Exit(1)
		}
	} else {
		targetNames, err = dag.TopologicalSort()
		if err != nil {
			fmt.Fprintf(os.Stderr, "Error: %s\n", err)
			os.Exit(1)
		}
	}

	cache := NewCache(configDir)
	executor := NewExecutor(dag, cache, configDir, *parallel, *noCache)
	results := executor.Execute(targetNames)

	report := makeReport(cfg.Pipeline.Name, results)

	data, _ := json.MarshalIndent(report, "", "  ")
	fmt.Println(string(data))

	if *reportPath != "" {
		os.WriteFile(*reportPath, data, 0644)
	}

	for _, r := range results {
		if r.Status == "failed" {
			os.Exit(1)
		}
	}
}

func cmdGraph(args []string) {
	fs := flag.NewFlagSet("graph", flag.ContinueOnError)
	configPath := fs.String("config", "", "path to pipeline config file")

	if err := fs.Parse(args); err != nil {
		os.Exit(1)
	}

	if *configPath == "" {
		fmt.Fprintf(os.Stderr, "Error: --config is required\n")
		os.Exit(1)
	}

	cfg, _, err := LoadConfig(*configPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %s\n", err)
		os.Exit(1)
	}

	dag, err := NewDAG(cfg.Targets)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %s\n", err)
		os.Exit(1)
	}

	fmt.Print(dag.ToDOT(cfg.Pipeline.Name))
}

func cmdClean(args []string) {
	fs := flag.NewFlagSet("clean", flag.ContinueOnError)
	configPath := fs.String("config", "", "path to pipeline config file")

	if err := fs.Parse(args); err != nil {
		os.Exit(1)
	}

	if *configPath == "" {
		fmt.Fprintf(os.Stderr, "Error: --config is required\n")
		os.Exit(1)
	}

	_, configDir, err := LoadConfig(*configPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %s\n", err)
		os.Exit(1)
	}

	cache := NewCache(configDir)
	if err := cache.Clean(); err != nil {
		fmt.Fprintf(os.Stderr, "Error cleaning cache: %s\n", err)
		os.Exit(1)
	}

	fmt.Fprintln(os.Stderr, "Cache cleaned.")
}

func cmdStatus(args []string) {
	fs := flag.NewFlagSet("status", flag.ContinueOnError)
	configPath := fs.String("config", "", "path to pipeline config file")

	if err := fs.Parse(args); err != nil {
		os.Exit(1)
	}

	if *configPath == "" {
		fmt.Fprintf(os.Stderr, "Error: --config is required\n")
		os.Exit(1)
	}

	cfg, configDir, err := LoadConfig(*configPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %s\n", err)
		os.Exit(1)
	}

	cache := NewCache(configDir)
	statuses := cache.StatusForTargets(cfg.Targets, configDir)

	output := struct {
		Targets []CacheStatusEntry `json:"targets"`
	}{Targets: statuses}

	data, _ := json.MarshalIndent(output, "", "  ")
	fmt.Println(string(data))
}
GOEOF

########################################
# Build the binary
########################################
go build -o buildctl .
