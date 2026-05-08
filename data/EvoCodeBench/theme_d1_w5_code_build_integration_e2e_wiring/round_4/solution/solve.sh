#!/bin/bash
set -e
cd /app

########################################
# graph.go - Add TransitiveReverseDeps and FindAllPaths
########################################
# We need to read the existing graph.go and append new methods.
# Since agent implementations vary, we write a complete graph.go that
# includes all existing functionality plus the new deps methods.

cat > graph.go << 'GOEOF'
package main

import (
	"fmt"
	"sort"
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

func (d *DAG) TransitiveReverseDeps(target string) map[string]bool {
	result := make(map[string]bool)
	var visit func(name string)
	visit = func(name string) {
		for _, rdep := range d.rdeps[name] {
			if !result[rdep] {
				result[rdep] = true
				visit(rdep)
			}
		}
	}
	visit(target)
	return result
}

func (d *DAG) FindAllPaths(from, to string) [][]string {
	var paths [][]string
	var dfs func(current string, path []string)
	dfs = func(current string, path []string) {
		path = append(path, current)
		if current == to {
			cp := make([]string, len(path))
			copy(cp, path)
			paths = append(paths, cp)
			return
		}
		for _, dep := range d.deps[current] {
			dfs(dep, path)
		}
	}
	dfs(from, nil)

	sort.Slice(paths, func(i, j int) bool {
		if len(paths[i]) != len(paths[j]) {
			return len(paths[i]) < len(paths[j])
		}
		for k := 0; k < len(paths[i]) && k < len(paths[j]); k++ {
			if paths[i][k] != paths[j][k] {
				return paths[i][k] < paths[j][k]
			}
		}
		return false
	})

	return paths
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

func (d *DAG) HasTarget(name string) bool {
	_, exists := d.targets[name]
	return exists
}

func (d *DAG) ToDOT(pipelineName string) string {
	var sb strings.Builder
	sb.WriteString(fmt.Sprintf("digraph %q {\n", pipelineName))

	for _, name := range d.order {
		deps := d.deps[name]
		if len(deps) == 0 {
			sb.WriteString(fmt.Sprintf("  %q;\n", name))
		}
		for _, dep := range deps {
			sb.WriteString(fmt.Sprintf("  %q -> %q;\n", name, dep))
		}
	}

	sb.WriteString("}\n")
	return sb.String()
}
GOEOF

########################################
# main.go - Add deps command
########################################
# Read current main.go, find the switch statement, add "deps" case
# Since agent implementations vary, we patch main.go using sed

# Add the deps case to the switch statement
if ! grep -q '"deps"' main.go; then
    sed -i 's/case "status":/case "deps":\n\t\tcmdDeps(args)\n\tcase "status":/' main.go

    # Update usage line
    sed -i 's/Commands: build, graph, clean, status/Commands: build, graph, clean, status, deps/' main.go

    # Add "sort" import (cmdDeps uses sort.Strings)
    if ! grep -q '"sort"' main.go; then
        sed -i '/"fmt"/a\\t"sort"' main.go
    fi

    # Append cmdDeps function
    cat >> main.go << 'GOEOF'

type DepsResult struct {
	Target         string   `json:"target"`
	DirectDeps     []string `json:"direct_deps"`
	TransitiveDeps []string `json:"transitive_deps"`
	ReverseDeps    []string `json:"reverse_deps"`
}

type WhyResult struct {
	From  string     `json:"from"`
	To    string     `json:"to"`
	Paths [][]string `json:"paths"`
}

type AffectedEntry struct {
	Target string `json:"target"`
	Direct bool   `json:"direct"`
}

type AffectedResult struct {
	RebuildOrder []AffectedEntry `json:"rebuild_order"`
}

type AffectedPlanResult struct {
	RebuildPlan [][]AffectedEntry `json:"rebuild_plan"`
}

type DepsError struct {
	Error string `json:"error"`
}

func cmdDeps(args []string) {
	fs := flag.NewFlagSet("deps", flag.ContinueOnError)
	configPath := fs.String("config", "", "path to pipeline config file")
	why := fs.Bool("why", false, "show dependency paths between two targets")
	affected := fs.Bool("affected", false, "show targets affected by file changes")
	plan := fs.Bool("plan", false, "group affected targets into parallel layers")
	vars := make(varFlag)
	fs.Var(&vars, "var", "set variable key=value (repeatable)")

	if err := fs.Parse(args); err != nil {
		os.Exit(1)
	}

	if *configPath == "" {
		fmt.Fprintf(os.Stderr, "Error: --config is required\n")
		os.Exit(1)
	}

	merged, err := LoadMergedConfig(*configPath, map[string]string(vars))
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %s\n", err)
		os.Exit(1)
	}

	dag, err := NewDAG(merged.Targets)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: %s\n", err)
		os.Exit(1)
	}

	remaining := fs.Args()

	if *affected {
		// Build file-to-target index
		fileSet := make(map[string]bool)
		for _, f := range remaining {
			fileSet[f] = true
		}

		directTargets := make(map[string]bool)
		for _, t := range merged.Targets {
			for _, inp := range t.Inputs {
				if fileSet[inp] {
					directTargets[t.Name] = true
					break
				}
			}
		}

		// Compute all affected targets (direct + transitive reverse deps)
		allAffected := make(map[string]bool)
		for name := range directTargets {
			allAffected[name] = true
			for rdep := range dag.TransitiveReverseDeps(name) {
				allAffected[rdep] = true
			}
		}

		// Get topological order and filter to affected
		topoOrder, _ := dag.TopologicalSort()

		if *plan {
			// Compute parallel layers
			layerOf := make(map[string]int)
			maxLayer := -1
			for _, name := range topoOrder {
				if !allAffected[name] {
					continue
				}
				layer := 0
				for _, dep := range dag.deps[name] {
					if allAffected[dep] {
						if layerOf[dep]+1 > layer {
							layer = layerOf[dep] + 1
						}
					}
				}
				layerOf[name] = layer
				if layer > maxLayer {
					maxLayer = layer
				}
			}

			var layers [][]AffectedEntry
			for l := 0; l <= maxLayer; l++ {
				var layerEntries []AffectedEntry
				for _, name := range topoOrder {
					if allAffected[name] && layerOf[name] == l {
						layerEntries = append(layerEntries, AffectedEntry{
							Target: name,
							Direct: directTargets[name],
						})
					}
				}
				sort.Slice(layerEntries, func(i, j int) bool {
					return layerEntries[i].Target < layerEntries[j].Target
				})
				layers = append(layers, layerEntries)
			}
			if layers == nil {
				layers = [][]AffectedEntry{}
			}

			result := AffectedPlanResult{RebuildPlan: layers}
			data, _ := json.MarshalIndent(result, "", "  ")
			fmt.Println(string(data))
		} else {
			var entries []AffectedEntry
			for _, name := range topoOrder {
				if allAffected[name] {
					entries = append(entries, AffectedEntry{
						Target: name,
						Direct: directTargets[name],
					})
				}
			}
			if entries == nil {
				entries = []AffectedEntry{}
			}

			result := AffectedResult{RebuildOrder: entries}
			data, _ := json.MarshalIndent(result, "", "  ")
			fmt.Println(string(data))
		}
	} else if *why {
		if len(remaining) < 2 {
			fmt.Fprintf(os.Stderr, "Error: --why requires two target names\n")
			os.Exit(1)
		}
		from := remaining[0]
		to := remaining[1]

		if !dag.HasTarget(from) {
			data, _ := json.MarshalIndent(DepsError{Error: fmt.Sprintf("unknown target: %s", from)}, "", "  ")
			fmt.Println(string(data))
			os.Exit(1)
		}
		if !dag.HasTarget(to) {
			data, _ := json.MarshalIndent(DepsError{Error: fmt.Sprintf("unknown target: %s", to)}, "", "  ")
			fmt.Println(string(data))
			os.Exit(1)
		}

		paths := dag.FindAllPaths(from, to)
		if paths == nil {
			paths = [][]string{}
		}

		result := WhyResult{
			From:  from,
			To:    to,
			Paths: paths,
		}
		data, _ := json.MarshalIndent(result, "", "  ")
		fmt.Println(string(data))
	} else {
		if len(remaining) < 1 {
			fmt.Fprintf(os.Stderr, "Error: target name is required\n")
			os.Exit(1)
		}
		target := remaining[0]

		if !dag.HasTarget(target) {
			data, _ := json.MarshalIndent(DepsError{Error: fmt.Sprintf("unknown target: %s", target)}, "", "  ")
			fmt.Println(string(data))
			os.Exit(1)
		}

		directDeps := dag.deps[target]
		if directDeps == nil {
			directDeps = []string{}
		}
		sorted := make([]string, len(directDeps))
		copy(sorted, directDeps)
		sort.Strings(sorted)

		transMap := dag.TransitiveDeps(target)
		var transDeps []string
		for dep := range transMap {
			transDeps = append(transDeps, dep)
		}
		sort.Strings(transDeps)
		if transDeps == nil {
			transDeps = []string{}
		}

		revMap := dag.TransitiveReverseDeps(target)
		var revDeps []string
		for rdep := range revMap {
			revDeps = append(revDeps, rdep)
		}
		sort.Strings(revDeps)
		if revDeps == nil {
			revDeps = []string{}
		}

		result := DepsResult{
			Target:         target,
			DirectDeps:     sorted,
			TransitiveDeps: transDeps,
			ReverseDeps:    revDeps,
		}
		data, _ := json.MarshalIndent(result, "", "  ")
		fmt.Println(string(data))
	}
}
GOEOF
fi

########################################
# Build the binary
########################################
go build -o buildctl .
