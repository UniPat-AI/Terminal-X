#!/usr/bin/env bash
set -euo pipefail

cd /app

# Create directory structure
mkdir -p cmd/repro-verify internal/manifest internal/graph internal/engine internal/fingerprint internal/verify internal/report

###############################################################################
# cmd/repro-verify/main.go
###############################################################################
cat > cmd/repro-verify/main.go << 'GOEOF'
package main

import (
	"fmt"
	"os"
	"strings"

	"repro-verify/internal/engine"
	"repro-verify/internal/fingerprint"
	"repro-verify/internal/graph"
	"repro-verify/internal/manifest"
	"repro-verify/internal/report"
	"repro-verify/internal/verify"
)

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: repro-verify <verify|fingerprint|graph> [args]")
		os.Exit(2)
	}
	switch os.Args[1] {
	case "verify":
		runVerify(os.Args[2:])
	case "fingerprint":
		runFingerprint(os.Args[2:])
	case "graph":
		runGraph(os.Args[2:])
	default:
		fmt.Fprintf(os.Stderr, "unknown command: %s\n", os.Args[1])
		os.Exit(2)
	}
}

func runVerify(args []string) {
	var manifestPath, steps, cacheDir, pipelineRoot string
	pipelineRoot = "."
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--steps":
			i++; steps = args[i]
		case "--cache-dir":
			i++; cacheDir = args[i]
		case "--pipeline-root":
			i++; pipelineRoot = args[i]
		default:
			if manifestPath == "" {
				manifestPath = args[i]
			} else {
				fmt.Fprintf(os.Stderr, "unexpected argument: %s\n", args[i])
				os.Exit(2)
			}
		}
		i++
	}
	if manifestPath == "" {
		fmt.Fprintln(os.Stderr, "usage: repro-verify verify <manifest.json> [flags]")
		os.Exit(2)
	}

	m, err := manifest.Load(manifestPath)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	if err := manifest.Validate(m); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}

	dag, err := graph.Build(m.Steps)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}

	var targetSteps []string
	if steps != "" {
		targetSteps = strings.Split(steps, ",")
	}

	results, err := verify.Run(m, dag, pipelineRoot, targetSteps, cacheDir)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}

	rep := report.Generate(m, dag, results, targetSteps)
	out, _ := report.Marshal(rep)
	fmt.Println(string(out))

	switch rep.OverallStatus {
	case "PASS":
		os.Exit(0)
	case "FAIL":
		os.Exit(1)
	default:
		os.Exit(2)
	}
}

func runFingerprint(args []string) {
	algo := "sha256"
	var filePath string
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--algorithm":
			i++; algo = args[i]
		default:
			if filePath == "" {
				filePath = args[i]
			}
		}
		i++
	}
	if filePath == "" {
		fmt.Fprintln(os.Stderr, "usage: repro-verify fingerprint <file> [--algorithm sha256|blake2b]")
		os.Exit(2)
	}
	fp, err := fingerprint.File(filePath, algo)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(2)
	}
	fmt.Println(fp)
}

func runGraph(args []string) {
	format := "json"
	var manifestPath string
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--format":
			i++; format = args[i]
		default:
			if manifestPath == "" {
				manifestPath = args[i]
			}
		}
		i++
	}
	if manifestPath == "" {
		fmt.Fprintln(os.Stderr, "usage: repro-verify graph <manifest.json> [--format json|dot]")
		os.Exit(2)
	}
	m, err := manifest.Load(manifestPath)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	if err := manifest.Validate(m); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	dag, err := graph.Build(m.Steps)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	switch format {
	case "json":
		out := graph.ToJSON(dag, m.Name)
		fmt.Println(string(out))
	case "dot":
		out := graph.ToDOT(dag, m.Name)
		fmt.Println(out)
	default:
		fmt.Fprintf(os.Stderr, "unknown format: %s\n", format)
		os.Exit(2)
	}
}

func init() {
	_ = engine.Execute // ensure import
}
GOEOF

###############################################################################
# internal/manifest/parser.go
###############################################################################
cat > internal/manifest/parser.go << 'GOEOF'
package manifest

import (
	"encoding/json"
	"fmt"
	"os"
	"regexp"
)

var nameRe = regexp.MustCompile(`^[a-z][a-z0-9_-]{0,63}$`)

type Manifest struct {
	Name         string            `json:"name"`
	Version      string            `json:"version"`
	Verification Verification      `json:"verification"`
	Environment  Environment       `json:"environment"`
	Steps        []Step            `json:"steps"`
	References   map[string]string `json:"references,omitempty"`
}

type Verification struct {
	Passes    int    `json:"passes"`
	Algorithm string `json:"algorithm"`
	Mode      string `json:"mode"`
}

type Environment struct {
	Locale              string            `json:"locale"`
	Timezone            string            `json:"timezone"`
	Seed                *int              `json:"seed,omitempty"`
	EnvVars             map[string]string `json:"env_vars,omitempty"`
	BlockedEnvVars      []string          `json:"blocked_env_vars,omitempty"`
	NormalizePaths      bool              `json:"normalize_paths"`
	NormalizeTimestamps bool              `json:"normalize_timestamps"`
}

type Step struct {
	ID             string            `json:"id"`
	Command        string            `json:"command"`
	WorkingDir     string            `json:"working_dir,omitempty"`
	Inputs         []string          `json:"inputs,omitempty"`
	Outputs        []string          `json:"outputs,omitempty"`
	DependsOn      []string          `json:"depends_on,omitempty"`
	TimeoutSeconds int               `json:"timeout_seconds,omitempty"`
	EnvOverrides   map[string]string `json:"env_overrides,omitempty"`
}

func Load(path string) (*Manifest, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		if os.IsNotExist(err) {
			return nil, fmt.Errorf("error: manifest not found: %s", path)
		}
		return nil, fmt.Errorf("error: reading manifest: %v", err)
	}
	var m Manifest
	if err := json.Unmarshal(data, &m); err != nil {
		return nil, fmt.Errorf("error: invalid manifest JSON: %v", err)
	}
	return &m, nil
}

func Validate(m *Manifest) error {
	if m.Name == "" {
		return fmt.Errorf("error: missing required field: name")
	}
	if !nameRe.MatchString(m.Name) {
		return fmt.Errorf("error: invalid name format: %q (must match ^[a-z][a-z0-9_-]{0,63}$)", m.Name)
	}
	if m.Version == "" {
		return fmt.Errorf("error: missing required field: version")
	}
	if m.Verification.Passes < 1 {
		return fmt.Errorf("error: passes must be >= 1, got %d", m.Verification.Passes)
	}
	if m.Verification.Algorithm != "sha256" && m.Verification.Algorithm != "blake2b" {
		return fmt.Errorf("error: invalid algorithm: %q (must be \"sha256\" or \"blake2b\")", m.Verification.Algorithm)
	}
	if m.Verification.Mode != "full" && m.Verification.Mode != "incremental" && m.Verification.Mode != "targeted" {
		return fmt.Errorf("error: invalid mode: %q (must be \"full\", \"incremental\", or \"targeted\")", m.Verification.Mode)
	}
	if len(m.Steps) == 0 {
		return fmt.Errorf("error: missing required field: steps")
	}

	// defaults
	if m.Environment.Locale == "" {
		m.Environment.Locale = "C"
	}
	if m.Environment.Timezone == "" {
		m.Environment.Timezone = "UTC"
	}

	ids := make(map[string]bool)
	for i := range m.Steps {
		s := &m.Steps[i]
		if s.ID == "" {
			return fmt.Errorf("error: missing required field: steps[%d].id", i)
		}
		if !nameRe.MatchString(s.ID) {
			return fmt.Errorf("error: invalid step id: %q (must match ^[a-z][a-z0-9_-]{0,63}$)", s.ID)
		}
		if ids[s.ID] {
			return fmt.Errorf("error: duplicate step id: %q", s.ID)
		}
		ids[s.ID] = true
		if s.Command == "" {
			return fmt.Errorf("error: missing required field: steps[%d].command", i)
		}
		if s.WorkingDir == "" {
			s.WorkingDir = "."
		}
		if s.TimeoutSeconds == 0 {
			s.TimeoutSeconds = 300
		}
	}

	for _, s := range m.Steps {
		for _, dep := range s.DependsOn {
			if !ids[dep] {
				return fmt.Errorf("error: unknown dependency: step %q depends on %q", s.ID, dep)
			}
		}
	}
	return nil
}
GOEOF

###############################################################################
# internal/graph/dag.go
###############################################################################
cat > internal/graph/dag.go << 'GOEOF'
package graph

import (
	"encoding/json"
	"fmt"
	"sort"
	"strings"

	"repro-verify/internal/manifest"
)

type DAG struct {
	Nodes           []string
	Edges           [][2]string
	AdjForward      map[string][]string // dep -> dependents
	AdjBackward     map[string][]string // node -> its dependencies
	TopoOrder       []string
	ParallelGroups  [][]string
	CriticalPath    []string
	TransitiveDeps  map[string][]string
}

type JSONGraph struct {
	Nodes          []string            `json:"nodes"`
	Edges          [][2]string         `json:"edges"`
	TopoOrder      []string            `json:"topological_order"`
	ParallelGroups [][]string          `json:"parallel_groups"`
	CriticalPath   []string            `json:"critical_path"`
	TransitiveDeps map[string][]string `json:"transitive_deps"`
}

func Build(steps []manifest.Step) (*DAG, error) {
	d := &DAG{
		AdjForward:  make(map[string][]string),
		AdjBackward: make(map[string][]string),
		TransitiveDeps: make(map[string][]string),
	}

	// First pass: register all nodes
	for _, s := range steps {
		d.Nodes = append(d.Nodes, s.ID)
		d.AdjBackward[s.ID] = s.DependsOn
	}

	// Second pass: build forward edges (separate to avoid overwriting)
	for _, s := range steps {
		for _, dep := range s.DependsOn {
			d.AdjForward[dep] = append(d.AdjForward[dep], s.ID)
			d.Edges = append(d.Edges, [2]string{dep, s.ID})
		}
	}

	sort.Strings(d.Nodes)
	sort.Slice(d.Edges, func(i, j int) bool {
		if d.Edges[i][0] != d.Edges[j][0] {
			return d.Edges[i][0] < d.Edges[j][0]
		}
		return d.Edges[i][1] < d.Edges[j][1]
	})

	if err := d.detectCycle(); err != nil {
		return nil, err
	}
	d.computeTopoOrder()
	d.computeParallelGroups()
	d.computeTransitiveDeps()
	d.computeCriticalPath()
	return d, nil
}

func (d *DAG) detectCycle() error {
	// BFS/DFS-based cycle detection — find shortest cycle, lexicographically smallest
	type state int
	const (
		white state = iota
		gray
		black
	)

	colors := make(map[string]state)
	parent := make(map[string]string)

	var bestCycle []string

	var dfs func(node string) bool
	dfs = func(node string) bool {
		colors[node] = gray
		neighbors := make([]string, len(d.AdjForward[node]))
		copy(neighbors, d.AdjForward[node])
		sort.Strings(neighbors)
		for _, next := range neighbors {
			if colors[next] == gray {
				// Found cycle: reconstruct
				cycle := []string{next}
				cur := node
				for cur != next {
					cycle = append([]string{cur}, cycle...)
					cur = parent[cur]
				}
				cycle = append([]string{next}, cycle...)

				if bestCycle == nil || len(cycle) < len(bestCycle) ||
					(len(cycle) == len(bestCycle) && cycleLess(cycle, bestCycle)) {
					bestCycle = cycle
				}
				return false // continue searching for shorter
			}
			if colors[next] == white {
				parent[next] = node
				dfs(next)
			}
		}
		colors[node] = black
		return false
	}

	// Process nodes in sorted order for determinism
	sorted := make([]string, len(d.Nodes))
	copy(sorted, d.Nodes)
	sort.Strings(sorted)
	for _, n := range sorted {
		if colors[n] == white {
			dfs(n)
		}
	}

	if bestCycle != nil {
		// Normalize: rotate to start from smallest element
		minIdx := 0
		for i, s := range bestCycle[:len(bestCycle)-1] {
			if s < bestCycle[minIdx] {
				minIdx = i
			}
		}
		normalized := make([]string, 0, len(bestCycle))
		for i := minIdx; i < len(bestCycle)-1; i++ {
			normalized = append(normalized, bestCycle[i])
		}
		for i := 0; i < minIdx; i++ {
			normalized = append(normalized, bestCycle[i])
		}
		normalized = append(normalized, normalized[0])
		return fmt.Errorf("error: cycle detected: %s", strings.Join(normalized, " -> "))
	}
	return nil
}

func cycleLess(a, b []string) bool {
	for i := 0; i < len(a) && i < len(b); i++ {
		if a[i] < b[i] {
			return true
		}
		if a[i] > b[i] {
			return false
		}
	}
	return len(a) < len(b)
}

func (d *DAG) computeTopoOrder() {
	inDeg := make(map[string]int)
	for _, n := range d.Nodes {
		inDeg[n] = len(d.AdjBackward[n])
	}

	var ready []string
	for _, n := range d.Nodes {
		if inDeg[n] == 0 {
			ready = append(ready, n)
		}
	}
	sort.Strings(ready)

	var order []string
	for len(ready) > 0 {
		// pick alphabetically smallest
		sort.Strings(ready)
		node := ready[0]
		ready = ready[1:]
		order = append(order, node)

		neighbors := make([]string, len(d.AdjForward[node]))
		copy(neighbors, d.AdjForward[node])
		sort.Strings(neighbors)
		for _, next := range neighbors {
			inDeg[next]--
			if inDeg[next] == 0 {
				ready = append(ready, next)
			}
		}
	}
	d.TopoOrder = order
}

func (d *DAG) computeParallelGroups() {
	groupOf := make(map[string]int)
	for _, n := range d.Nodes {
		g := 0
		for _, dep := range d.AdjBackward[n] {
			if groupOf[dep]+1 > g {
				g = groupOf[dep] + 1
			}
		}
		groupOf[n] = g
	}

	maxGroup := 0
	for _, g := range groupOf {
		if g > maxGroup {
			maxGroup = g
		}
	}

	groups := make([][]string, maxGroup+1)
	for _, n := range d.Nodes {
		g := groupOf[n]
		groups[g] = append(groups[g], n)
	}
	for i := range groups {
		sort.Strings(groups[i])
	}
	d.ParallelGroups = groups
}

func (d *DAG) computeTransitiveDeps() {
	for _, n := range d.TopoOrder {
		deps := make(map[string]bool)
		for _, dep := range d.AdjBackward[n] {
			deps[dep] = true
			for _, td := range d.TransitiveDeps[dep] {
				deps[td] = true
			}
		}
		sorted := make([]string, 0, len(deps))
		for dep := range deps {
			sorted = append(sorted, dep)
		}
		sort.Strings(sorted)
		d.TransitiveDeps[n] = sorted
	}
}

func (d *DAG) computeCriticalPath() {
	// longest path (by # of nodes) ending at each node
	dist := make(map[string]int)
	prev := make(map[string]string)

	for _, n := range d.TopoOrder {
		dist[n] = 1 // node itself
		for _, dep := range d.AdjBackward[n] {
			candidate := dist[dep] + 1
			if candidate > dist[n] {
				dist[n] = candidate
				prev[n] = dep
			} else if candidate == dist[n] {
				// prefer lex smaller path
				pathA := reconstructPath(prev, n)
				oldPrev := prev[n]
				prev[n] = dep
				pathB := reconstructPath(prev, n)
				if !pathLess(pathB, pathA) {
					prev[n] = oldPrev
				}
			}
		}
	}

	// find node with longest path
	var bestNode string
	bestLen := 0
	for _, n := range d.Nodes {
		if dist[n] > bestLen || (dist[n] == bestLen && (bestNode == "" || pathLess(reconstructPath(prev, n), reconstructPath(prev, bestNode)))) {
			bestLen = dist[n]
			bestNode = n
		}
	}

	if bestNode != "" {
		d.CriticalPath = reconstructPath(prev, bestNode)
	}
}

func reconstructPath(prev map[string]string, node string) []string {
	var path []string
	cur := node
	for cur != "" {
		path = append([]string{cur}, path...)
		cur = prev[cur]
	}
	return path
}

func pathLess(a, b []string) bool {
	for i := 0; i < len(a) && i < len(b); i++ {
		if a[i] < b[i] {
			return true
		}
		if a[i] > b[i] {
			return false
		}
	}
	return len(a) < len(b)
}

func ToJSON(d *DAG, name string) []byte {
	jg := JSONGraph{
		Nodes:          d.Nodes,
		Edges:          d.Edges,
		TopoOrder:      d.TopoOrder,
		ParallelGroups: d.ParallelGroups,
		CriticalPath:   d.CriticalPath,
		TransitiveDeps: d.TransitiveDeps,
	}
	if jg.Nodes == nil {
		jg.Nodes = []string{}
	}
	if jg.Edges == nil {
		jg.Edges = [][2]string{}
	}
	if jg.TopoOrder == nil {
		jg.TopoOrder = []string{}
	}
	if jg.ParallelGroups == nil {
		jg.ParallelGroups = [][]string{}
	}
	if jg.CriticalPath == nil {
		jg.CriticalPath = []string{}
	}
	if jg.TransitiveDeps == nil {
		jg.TransitiveDeps = make(map[string][]string)
	}
	// ensure empty arrays not nil for JSON
	for k, v := range jg.TransitiveDeps {
		if v == nil {
			jg.TransitiveDeps[k] = []string{}
		}
	}
	data, _ := json.MarshalIndent(jg, "", "  ")
	return data
}

func ToDOT(d *DAG, name string) string {
	var b strings.Builder
	fmt.Fprintf(&b, "digraph %q {\n", name)
	for _, n := range d.Nodes {
		fmt.Fprintf(&b, "  %q;\n", n)
	}
	for _, e := range d.Edges {
		fmt.Fprintf(&b, "  %q -> %q;\n", e[0], e[1])
	}
	b.WriteString("}")
	return b.String()
}
GOEOF

###############################################################################
# internal/fingerprint/hasher.go
###############################################################################
cat > internal/fingerprint/hasher.go << 'GOEOF'
package fingerprint

import (
	"crypto/sha256"
	"crypto/sha512"
	"encoding/hex"
	"fmt"
	"os"
)

func File(path, algo string) (string, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return "", fmt.Errorf("file not found or read error: %s", path)
	}
	return Bytes(data, algo)
}

func Bytes(data []byte, algo string) (string, error) {
	switch algo {
	case "sha256":
		h := sha256.Sum256(data)
		return "sha256:" + hex.EncodeToString(h[:]), nil
	case "blake2b":
		// Per spec: compute SHA-512 and truncate to first 32 bytes
		h := sha512.Sum512(data)
		return "blake2b:" + hex.EncodeToString(h[:32]), nil
	default:
		return "", fmt.Errorf("invalid algorithm: %q", algo)
	}
}
GOEOF

###############################################################################
# internal/engine/executor.go
###############################################################################
cat > internal/engine/executor.go << 'GOEOF'
package engine

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"time"

	"repro-verify/internal/manifest"
)

type StepResult struct {
	ID           string
	ExitCode     int
	TimingMs     int64
	Error        string
	Status       string // "OK", "ERROR", "TIMEOUT"
}

func Execute(step *manifest.Step, env *manifest.Environment, pipelineRoot string) StepResult {
	wd := filepath.Join(pipelineRoot, step.WorkingDir)
	timeout := time.Duration(step.TimeoutSeconds) * time.Second

	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()

	cmd := exec.CommandContext(ctx, "sh", "-c", step.Command)
	cmd.Dir = wd
	cmd.Env = buildEnv(env, step, wd)
	cmd.Stdout = os.Stderr // route step output to stderr so it doesn't pollute report
	cmd.Stderr = os.Stderr

	start := time.Now()
	err := cmd.Run()
	elapsed := time.Since(start).Milliseconds()

	if ctx.Err() == context.DeadlineExceeded {
		return StepResult{
			ID:       step.ID,
			ExitCode: -1,
			TimingMs: elapsed,
			Status:   "TIMEOUT",
			Error:    fmt.Sprintf("step timed out after %d seconds", step.TimeoutSeconds),
		}
	}
	if err != nil {
		exitCode := 1
		if exitErr, ok := err.(*exec.ExitError); ok {
			exitCode = exitErr.ExitCode()
		}
		return StepResult{
			ID:       step.ID,
			ExitCode: exitCode,
			TimingMs: elapsed,
			Status:   "ERROR",
			Error:    fmt.Sprintf("exit code %d", exitCode),
		}
	}
	return StepResult{
		ID:       step.ID,
		ExitCode: 0,
		TimingMs: elapsed,
		Status:   "OK",
	}
}

func buildEnv(env *manifest.Environment, step *manifest.Step, wd string) []string {
	// 1. Start with current OS environment
	osEnv := os.Environ()
	envMap := make(map[string]string)
	for _, e := range osEnv {
		idx := -1
		for i, c := range e {
			if c == '=' {
				idx = i
				break
			}
		}
		if idx >= 0 {
			envMap[e[:idx]] = e[idx+1:]
		}
	}

	// 2. Set locale
	envMap["LC_ALL"] = env.Locale

	// 3. Set timezone
	envMap["TZ"] = env.Timezone

	// 4. Set seed if present
	if env.Seed != nil {
		envMap["REPRO_SEED"] = strconv.Itoa(*env.Seed)
	}

	// 5. Set SOURCE_DATE_EPOCH if normalize_timestamps
	if env.NormalizeTimestamps {
		envMap["SOURCE_DATE_EPOCH"] = "0"
	}

	// 6. Apply manifest env_vars
	for k, v := range env.EnvVars {
		envMap[k] = v
	}

	// 7. Apply step env_overrides
	for k, v := range step.EnvOverrides {
		envMap[k] = v
	}

	// 8. Remove blocked vars
	for _, blocked := range env.BlockedEnvVars {
		delete(envMap, blocked)
	}

	// Set PWD if normalize_paths
	if env.NormalizePaths {
		envMap["PWD"] = wd
	}

	result := make([]string, 0, len(envMap))
	for k, v := range envMap {
		result = append(result, k+"="+v)
	}
	return result
}
GOEOF

###############################################################################
# internal/verify/verifier.go
###############################################################################
cat > internal/verify/verifier.go << 'GOEOF'
package verify

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"repro-verify/internal/engine"
	"repro-verify/internal/fingerprint"
	"repro-verify/internal/graph"
	"repro-verify/internal/manifest"
)

type PassResult struct {
	StepResults map[string]*StepPassResult
}

type StepPassResult struct {
	ExecResult engine.StepResult
	OutputFPs  map[string]string // output path -> fingerprint
}

type VerifyResults struct {
	Passes       []*PassResult
	StepMap      map[string]*manifest.Step
	FailedSteps  map[string]string // step_id -> error reason
	SkippedSteps map[string]bool
}

func Run(m *manifest.Manifest, dag *graph.DAG, pipelineRoot string, targetSteps []string, cacheDir string) (*VerifyResults, error) {
	results := &VerifyResults{
		StepMap:      make(map[string]*manifest.Step),
		FailedSteps:  make(map[string]string),
		SkippedSteps: make(map[string]bool),
	}
	for i := range m.Steps {
		results.StepMap[m.Steps[i].ID] = &m.Steps[i]
	}

	// Determine which steps to execute
	stepsToExecute := determineStepsToExecute(m, dag, targetSteps)
	stepsToVerify := determineStepsToVerify(m, dag, targetSteps)

	// Mark skipped steps
	for _, n := range dag.Nodes {
		if !stepsToExecute[n] {
			results.SkippedSteps[n] = true
		}
	}

	// Handle incremental mode cache
	var cachedOutputs map[string]map[string]string // step -> output -> fp
	var reExecuted map[string]bool
	if m.Verification.Mode == "incremental" && cacheDir != "" {
		cachedOutputs, reExecuted = loadCache(m, dag, pipelineRoot, cacheDir, stepsToExecute)
	} else {
		reExecuted = make(map[string]bool)
	}

	// Run passes
	for p := 0; p < m.Verification.Passes; p++ {
		pr, err := runPass(m, dag, pipelineRoot, stepsToExecute, stepsToVerify, cachedOutputs, reExecuted, p)
		if err != nil {
			return nil, err
		}
		results.Passes = append(results.Passes, pr)
	}

	// Update cache for incremental mode
	if m.Verification.Mode == "incremental" && cacheDir != "" && len(results.Passes) > 0 {
		updateCache(m, dag, pipelineRoot, cacheDir, results.Passes[0], reExecuted)
	}

	return results, nil
}

func determineStepsToExecute(m *manifest.Manifest, dag *graph.DAG, targetSteps []string) map[string]bool {
	if m.Verification.Mode == "targeted" && len(targetSteps) > 0 {
		// target steps + transitive deps
		exec := make(map[string]bool)
		for _, t := range targetSteps {
			exec[t] = true
			for _, dep := range dag.TransitiveDeps[t] {
				exec[dep] = true
			}
		}
		return exec
	}
	// full or incremental: execute all
	exec := make(map[string]bool)
	for _, n := range dag.Nodes {
		exec[n] = true
	}
	return exec
}

func determineStepsToVerify(m *manifest.Manifest, dag *graph.DAG, targetSteps []string) map[string]bool {
	if m.Verification.Mode == "targeted" && len(targetSteps) > 0 {
		verify := make(map[string]bool)
		for _, t := range targetSteps {
			verify[t] = true
		}
		return verify
	}
	verify := make(map[string]bool)
	for _, n := range dag.Nodes {
		verify[n] = true
	}
	return verify
}

func runPass(m *manifest.Manifest, dag *graph.DAG, pipelineRoot string, stepsToExecute, stepsToVerify map[string]bool, cachedOutputs map[string]map[string]string, reExecuted map[string]bool, passNum int) (*PassResult, error) {
	pr := &PassResult{
		StepResults: make(map[string]*StepPassResult),
	}

	// Create temp dir for this pass
	tmpDir, err := os.MkdirTemp("", fmt.Sprintf("repro-verify-pass-%d-", passNum))
	if err != nil {
		return nil, fmt.Errorf("error: creating temp dir: %v", err)
	}
	defer os.RemoveAll(tmpDir)

	// Copy pipeline root contents to temp dir
	if err := copyDir(pipelineRoot, tmpDir); err != nil {
		return nil, fmt.Errorf("error: copying pipeline root: %v", err)
	}

	failedDeps := make(map[string]string) // step -> reason

	for _, stepID := range dag.TopoOrder {
		if !stepsToExecute[stepID] {
			continue
		}

		step := findStep(m.Steps, stepID)
		spr := &StepPassResult{
			OutputFPs: make(map[string]string),
		}

		// Check if any dependency failed
		if reason, ok := failedDeps[stepID]; ok {
			spr.ExecResult = engine.StepResult{
				ID:     stepID,
				Status: "ERROR",
				Error:  reason,
			}
			// Cascade to dependents
			for _, dep := range dag.AdjForward[stepID] {
				failedDeps[dep] = fmt.Sprintf("dependency failed: %s", stepID)
			}
			pr.StepResults[stepID] = spr
			continue
		}

		// Check for dependency failures
		depFailed := false
		for _, dep := range step.DependsOn {
			if prevResult, ok := pr.StepResults[dep]; ok {
				if prevResult.ExecResult.Status != "OK" {
					failedDeps[stepID] = fmt.Sprintf("dependency failed: %s", dep)
					depFailed = true
					break
				}
			}
		}
		if depFailed {
			spr.ExecResult = engine.StepResult{
				ID:     stepID,
				Status: "ERROR",
				Error:  failedDeps[stepID],
			}
			for _, next := range dag.AdjForward[stepID] {
				failedDeps[next] = fmt.Sprintf("dependency failed: %s", stepID)
			}
			pr.StepResults[stepID] = spr
			continue
		}

		// Check inputs exist
		inputMissing := false
		for _, inp := range step.Inputs {
			p := filepath.Join(tmpDir, inp)
			if _, err := os.Stat(p); os.IsNotExist(err) {
				spr.ExecResult = engine.StepResult{
					ID:     stepID,
					Status: "ERROR",
					Error:  fmt.Sprintf("missing input: %s", inp),
				}
				for _, next := range dag.AdjForward[stepID] {
					failedDeps[next] = fmt.Sprintf("dependency failed: %s", stepID)
				}
				inputMissing = true
				break
			}
		}
		if inputMissing {
			pr.StepResults[stepID] = spr
			continue
		}

		// Check incremental cache
		if cachedOutputs != nil && !reExecuted[stepID] {
			if cached, ok := cachedOutputs[stepID]; ok {
				spr.ExecResult = engine.StepResult{
					ID:     stepID,
					Status: "OK",
				}
				spr.OutputFPs = cached
				pr.StepResults[stepID] = spr
				continue
			}
		}

		// Execute step
		tmpStep := *step
		tmpStep.WorkingDir = step.WorkingDir
		result := engine.Execute(&tmpStep, &m.Environment, tmpDir)
		spr.ExecResult = result

		if result.Status != "OK" {
			for _, next := range dag.AdjForward[stepID] {
				if result.Status == "TIMEOUT" {
					failedDeps[next] = fmt.Sprintf("dependency timed out: %s", stepID)
				} else {
					failedDeps[next] = fmt.Sprintf("dependency failed: %s", stepID)
				}
			}
			pr.StepResults[stepID] = spr
			continue
		}

		// Check outputs exist and fingerprint
		for _, out := range step.Outputs {
			p := filepath.Join(tmpDir, out)
			if _, err := os.Stat(p); os.IsNotExist(err) {
				spr.ExecResult = engine.StepResult{
					ID:     stepID,
					Status: "ERROR",
					Error:  fmt.Sprintf("missing output: %s", out),
				}
				for _, next := range dag.AdjForward[stepID] {
					failedDeps[next] = fmt.Sprintf("dependency failed: %s", stepID)
				}
				break
			}
			fp, err := fingerprint.File(p, m.Verification.Algorithm)
			if err != nil {
				spr.ExecResult = engine.StepResult{
					ID:     stepID,
					Status: "ERROR",
					Error:  fmt.Sprintf("fingerprinting failed: %s: %v", out, err),
				}
				break
			}
			spr.OutputFPs[out] = fp
		}

		pr.StepResults[stepID] = spr
	}

	return pr, nil
}

func findStep(steps []manifest.Step, id string) *manifest.Step {
	for i := range steps {
		if steps[i].ID == id {
			return &steps[i]
		}
	}
	return nil
}

func copyDir(src, dst string) error {
	entries, err := os.ReadDir(src)
	if err != nil {
		return err
	}
	for _, e := range entries {
		sp := filepath.Join(src, e.Name())
		dp := filepath.Join(dst, e.Name())
		if e.IsDir() {
			if err := os.MkdirAll(dp, 0755); err != nil {
				return err
			}
			if err := copyDir(sp, dp); err != nil {
				return err
			}
		} else {
			data, err := os.ReadFile(sp)
			if err != nil {
				return err
			}
			if err := os.WriteFile(dp, data, 0644); err != nil {
				return err
			}
		}
	}
	return nil
}

// Cache handling for incremental mode
func loadCache(m *manifest.Manifest, dag *graph.DAG, pipelineRoot, cacheDir string, stepsToExec map[string]bool) (map[string]map[string]string, map[string]bool) {
	cached := make(map[string]map[string]string)
	reExec := make(map[string]bool)

	for _, stepID := range dag.TopoOrder {
		if !stepsToExec[stepID] {
			continue
		}
		step := findStep(m.Steps, stepID)

		// Check if any dependency was re-executed
		depReExec := false
		for _, dep := range step.DependsOn {
			if reExec[dep] {
				depReExec = true
				break
			}
		}

		stepCacheDir := filepath.Join(cacheDir, stepID)
		inputsFile := filepath.Join(stepCacheDir, "inputs.json")
		outputsFile := filepath.Join(stepCacheDir, "outputs.json")

		if depReExec {
			reExec[stepID] = true
			continue
		}

		// Check if cache exists
		if _, err := os.Stat(inputsFile); os.IsNotExist(err) {
			reExec[stepID] = true
			continue
		}

		// Compare input fingerprints
		cachedInputsData, err := os.ReadFile(inputsFile)
		if err != nil {
			reExec[stepID] = true
			continue
		}
		var cachedInputs map[string]string
		if err := json.Unmarshal(cachedInputsData, &cachedInputs); err != nil {
			reExec[stepID] = true
			continue
		}

		// Compute current input fingerprints
		currentInputs := make(map[string]string)
		changed := false
		for _, inp := range step.Inputs {
			fp, err := fingerprint.File(filepath.Join(pipelineRoot, inp), m.Verification.Algorithm)
			if err != nil {
				changed = true
				break
			}
			currentInputs[inp] = fp
		}
		if !changed {
			if len(currentInputs) != len(cachedInputs) {
				changed = true
			} else {
				for k, v := range currentInputs {
					if cachedInputs[k] != v {
						changed = true
						break
					}
				}
			}
		}

		if changed {
			reExec[stepID] = true
			continue
		}

		// Load cached outputs
		cachedOutputsData, err := os.ReadFile(outputsFile)
		if err != nil {
			reExec[stepID] = true
			continue
		}
		var outputs map[string]string
		if err := json.Unmarshal(cachedOutputsData, &outputs); err != nil {
			reExec[stepID] = true
			continue
		}

		cached[stepID] = outputs
	}

	return cached, reExec
}

func updateCache(m *manifest.Manifest, dag *graph.DAG, pipelineRoot, cacheDir string, passResult *PassResult, reExecuted map[string]bool) {
	for stepID, reExec := range reExecuted {
		if !reExec {
			continue
		}
		spr, ok := passResult.StepResults[stepID]
		if !ok || spr.ExecResult.Status != "OK" {
			continue
		}
		step := findStep(m.Steps, stepID)

		stepCacheDir := filepath.Join(cacheDir, stepID)
		os.MkdirAll(stepCacheDir, 0755)

		// Save input fingerprints
		inputs := make(map[string]string)
		for _, inp := range step.Inputs {
			fp, _ := fingerprint.File(filepath.Join(pipelineRoot, inp), m.Verification.Algorithm)
			inputs[inp] = fp
		}
		data, _ := json.Marshal(inputs)
		os.WriteFile(filepath.Join(stepCacheDir, "inputs.json"), data, 0644)

		// Save output fingerprints
		data, _ = json.Marshal(spr.OutputFPs)
		os.WriteFile(filepath.Join(stepCacheDir, "outputs.json"), data, 0644)
	}
}

// Hint type detection
func DetectHintType(outputPath string, passes []string, step *manifest.Step, env *manifest.Environment) string {
	// Check if command or env suggests randomness
	if env.Seed != nil {
		cmdLower := strings.ToLower(step.Command)
		if strings.Contains(cmdLower, "rand") || strings.Contains(cmdLower, "random") || strings.Contains(cmdLower, "shuffle") {
			return "random"
		}
	}

	// Check for timestamp patterns — would need to read actual file content
	// This is best-effort; default to "unknown"
	return "unknown"
}
GOEOF

###############################################################################
# internal/report/reporter.go
###############################################################################
cat > internal/report/reporter.go << 'GOEOF'
package report

import (
	"encoding/json"
	"strings"
	"time"

	"repro-verify/internal/graph"
	"repro-verify/internal/manifest"
	"repro-verify/internal/verify"
)

type Report struct {
	ManifestName       string              `json:"manifest_name"`
	ManifestVersion    string              `json:"manifest_version"`
	Timestamp          string              `json:"timestamp"`
	OverallStatus      string              `json:"overall_status"`
	VerificationConfig VerificationConfig  `json:"verification_config"`
	EnvironmentConfig  EnvironmentConfig   `json:"environment_config"`
	Steps              []StepReport        `json:"steps"`
	DependencyAnalysis DependencyAnalysis  `json:"dependency_analysis"`
	NonDetHints        []NonDetHint        `json:"non_determinism_hints"`
	Summary            Summary             `json:"summary"`
}

type VerificationConfig struct {
	Passes        int       `json:"passes"`
	Algorithm     string    `json:"algorithm"`
	Mode          string    `json:"mode"`
	TargetedSteps *[]string `json:"targeted_steps"`
}

type EnvironmentConfig struct {
	Locale              string   `json:"locale"`
	Timezone            string   `json:"timezone"`
	Seed                *int     `json:"seed"`
	NormalizePaths      bool     `json:"normalize_paths"`
	NormalizeTimestamps bool     `json:"normalize_timestamps"`
	BlockedEnvVars      []string `json:"blocked_env_vars"`
}

type StepReport struct {
	ID             string         `json:"id"`
	ExecutionOrder int            `json:"execution_order"`
	Status         string         `json:"status"`
	Outputs        []OutputReport `json:"outputs"`
	TimingMs       []int64        `json:"timing_ms"`
	ErrorMessage   *string        `json:"error_message"`
}

type OutputReport struct {
	Path               string   `json:"path"`
	Fingerprints       []string `json:"fingerprints"`
	Reference          *string  `json:"reference"`
	ReferenceMatch     *bool    `json:"reference_match"`
	CrossPassConsistent bool    `json:"cross_pass_consistent"`
	VarianceDetail     *string  `json:"variance_detail"`
}

type DependencyAnalysis struct {
	TopoOrder      []string   `json:"topological_order"`
	ParallelGroups [][]string `json:"parallel_groups"`
	CriticalPath   []string   `json:"critical_path"`
	TotalSteps     int        `json:"total_steps"`
	MaxParallelism int        `json:"max_parallelism"`
}

type NonDetHint struct {
	Output   string `json:"output"`
	StepID   string `json:"step_id"`
	HintType string `json:"hint_type"`
	Detail   string `json:"detail"`
}

type Summary struct {
	TotalOutputs        int `json:"total_outputs"`
	ConsistentOutputs   int `json:"consistent_outputs"`
	InconsistentOutputs int `json:"inconsistent_outputs"`
	ReferenceMatches    int `json:"reference_matches"`
	ReferenceMismatches int `json:"reference_mismatches"`
	StepsPassed         int `json:"steps_passed"`
	StepsFailed         int `json:"steps_failed"`
	StepsError          int `json:"steps_error"`
	StepsSkipped        int `json:"steps_skipped"`
	StepsTimeout        int `json:"steps_timeout"`
}

func Generate(m *manifest.Manifest, dag *graph.DAG, results *verify.VerifyResults, targetSteps []string) *Report {
	r := &Report{
		ManifestName:    m.Name,
		ManifestVersion: m.Version,
		Timestamp:       time.Now().UTC().Format(time.RFC3339),
		VerificationConfig: VerificationConfig{
			Passes:    m.Verification.Passes,
			Algorithm: m.Verification.Algorithm,
			Mode:      m.Verification.Mode,
		},
		EnvironmentConfig: EnvironmentConfig{
			Locale:              m.Environment.Locale,
			Timezone:            m.Environment.Timezone,
			Seed:                m.Environment.Seed,
			NormalizePaths:      m.Environment.NormalizePaths,
			NormalizeTimestamps: m.Environment.NormalizeTimestamps,
			BlockedEnvVars:      m.Environment.BlockedEnvVars,
		},
	}

	if r.EnvironmentConfig.BlockedEnvVars == nil {
		r.EnvironmentConfig.BlockedEnvVars = []string{}
	}

	if m.Verification.Mode == "targeted" && len(targetSteps) > 0 {
		r.VerificationConfig.TargetedSteps = &targetSteps
	}

	// Dependency analysis
	maxPar := 0
	for _, g := range dag.ParallelGroups {
		if len(g) > maxPar {
			maxPar = len(g)
		}
	}
	r.DependencyAnalysis = DependencyAnalysis{
		TopoOrder:      dag.TopoOrder,
		ParallelGroups: dag.ParallelGroups,
		CriticalPath:   dag.CriticalPath,
		TotalSteps:     len(dag.Nodes),
		MaxParallelism: maxPar,
	}

	// Build step reports
	hasError := false
	hasFail := false
	stepsToVerify := make(map[string]bool)
	if m.Verification.Mode == "targeted" && len(targetSteps) > 0 {
		for _, t := range targetSteps {
			stepsToVerify[t] = true
		}
	} else {
		for _, n := range dag.Nodes {
			stepsToVerify[n] = true
		}
	}

	execOrder := 0
	for _, stepID := range dag.TopoOrder {
		step := results.StepMap[stepID]
		sr := StepReport{
			ID: stepID,
		}

		if results.SkippedSteps[stepID] {
			sr.Status = "SKIPPED"
			sr.ExecutionOrder = 0
			sr.Outputs = []OutputReport{}
			sr.TimingMs = []int64{}
			r.Steps = append(r.Steps, sr)
			r.Summary.StepsSkipped++
			continue
		}

		execOrder++
		sr.ExecutionOrder = execOrder

		// Collect timing and outputs from all passes
		var timings []int64
		outputFPs := make(map[string][]string) // output path -> fingerprints per pass
		stepStatus := "PASS"

		for _, pass := range results.Passes {
			spr, ok := pass.StepResults[stepID]
			if !ok {
				continue
			}
			timings = append(timings, spr.ExecResult.TimingMs)

			if spr.ExecResult.Status == "TIMEOUT" {
				stepStatus = "TIMEOUT"
				errMsg := spr.ExecResult.Error
				sr.ErrorMessage = &errMsg
			} else if spr.ExecResult.Status == "ERROR" {
				stepStatus = "ERROR"
				errMsg := spr.ExecResult.Error
				sr.ErrorMessage = &errMsg
			}

			for outPath, fp := range spr.OutputFPs {
				outputFPs[outPath] = append(outputFPs[outPath], fp)
			}
		}
		sr.TimingMs = timings
		if sr.TimingMs == nil {
			sr.TimingMs = []int64{}
		}

		// Build output reports
		for _, out := range step.Outputs {
			or := OutputReport{
				Path:         out,
				Fingerprints: outputFPs[out],
			}
			if or.Fingerprints == nil {
				or.Fingerprints = []string{}
			}

			// Cross-pass consistency
			if len(or.Fingerprints) <= 1 {
				or.CrossPassConsistent = true
			} else {
				consistent := true
				for i := 1; i < len(or.Fingerprints); i++ {
					if or.Fingerprints[i] != or.Fingerprints[0] {
						consistent = false
						break
					}
				}
				or.CrossPassConsistent = consistent
			}

			// Reference matching
			if ref, ok := m.References[out]; ok {
				or.Reference = &ref
				if len(or.Fingerprints) > 0 {
					match := or.Fingerprints[0] == ref
					or.ReferenceMatch = &match
					if !match && stepsToVerify[stepID] {
						hasFail = true
					}
				}
			}

			if !or.CrossPassConsistent && stepsToVerify[stepID] {
				hasFail = true
				hint := verify.DetectHintType(out, or.Fingerprints, step, &m.Environment)
				detail := "output fingerprints differ across verification passes"
				or.VarianceDetail = &detail
				r.NonDetHints = append(r.NonDetHints, NonDetHint{
					Output:   out,
					StepID:   stepID,
					HintType: hint,
					Detail:   detail,
				})
			}

			sr.Outputs = append(sr.Outputs, or)
		}
		if sr.Outputs == nil {
			sr.Outputs = []OutputReport{}
		}

		// Determine final step status
		if stepStatus == "TIMEOUT" {
			sr.Status = "TIMEOUT"
			hasError = true
			r.Summary.StepsTimeout++
		} else if stepStatus == "ERROR" {
			sr.Status = "ERROR"
			hasError = true
			r.Summary.StepsError++
		} else if stepsToVerify[stepID] {
			// Check if any output failed
			failed := false
			for _, out := range sr.Outputs {
				if !out.CrossPassConsistent {
					failed = true
				}
				if out.ReferenceMatch != nil && !*out.ReferenceMatch {
					failed = true
				}
			}
			if failed {
				sr.Status = "FAIL"
				r.Summary.StepsFailed++
			} else {
				sr.Status = "PASS"
				r.Summary.StepsPassed++
			}
		} else {
			// Executed but not verified (targeted mode dependency)
			sr.Status = "PASS"
			r.Summary.StepsPassed++
		}

		r.Steps = append(r.Steps, sr)
	}

	// Compute summary
	for _, sr := range r.Steps {
		for _, out := range sr.Outputs {
			r.Summary.TotalOutputs++
			if out.CrossPassConsistent {
				r.Summary.ConsistentOutputs++
			} else {
				r.Summary.InconsistentOutputs++
			}
			if out.ReferenceMatch != nil {
				if *out.ReferenceMatch {
					r.Summary.ReferenceMatches++
				} else {
					r.Summary.ReferenceMismatches++
				}
			}
		}
	}

	if r.NonDetHints == nil {
		r.NonDetHints = []NonDetHint{}
	}

	// Overall status
	if hasError {
		r.OverallStatus = "ERROR"
	} else if hasFail {
		r.OverallStatus = "FAIL"
	} else {
		r.OverallStatus = "PASS"
	}

	return r
}

func Marshal(r *Report) ([]byte, error) {
	return json.MarshalIndent(r, "", "  ")
}

// Ensure import is used
var _ = strings.Contains
GOEOF

# Build the tool
cd /app && go build -o repro-verify ./cmd/repro-verify
