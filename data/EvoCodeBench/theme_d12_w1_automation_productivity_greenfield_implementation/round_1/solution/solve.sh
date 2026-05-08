#!/usr/bin/env bash
set -euo pipefail

cd /app

mkdir -p cmd/flowr

cat > cmd/flowr/main.go <<'GO_EOF'
package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"

	"gopkg.in/yaml.v3"
)

// ------------------------- constants -------------------------

const rfc3339Milli = "2006-01-02T15:04:05.000Z"

var stepNameRe = regexp.MustCompile(`^[A-Za-z0-9_][A-Za-z0-9_.-]*$`)
var identRe = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*$`)

var allowedTopKeys = map[string]struct{}{
	"version": {}, "env": {}, "steps": {},
}
var allowedStepKeys = map[string]struct{}{
	"name": {}, "cmd": {}, "needs": {}, "env": {},
	"retries": {}, "timeout_ms": {}, "on_failure": {},
	"matrix": {},
}

// ------------------------- errors/exits -------------------------

func exitf(code int, format string, a ...interface{}) {
	fmt.Fprintf(os.Stderr, format+"\n", a...)
	os.Exit(code)
}

// ------------------------- source step -------------------------

type MatrixAxis struct {
	Name   string
	Values []string
}

type SrcStep struct {
	Name      string
	Cmd       string
	Needs     []string
	Env       map[string]string
	EnvKeys   []string // preserve declaration order-ish; we use sorted order for interp
	Retries   int
	TimeoutMs int
	OnFailure string
	Matrix    []MatrixAxis // empty => no matrix
	SrcIndex  int
}

type Workflow struct {
	Version int
	Env     map[string]string
	Steps   []SrcStep
}

// ------------------------- parsing helpers -------------------------

func mapKeys(n *yaml.Node) []string {
	keys := []string{}
	if n == nil || n.Kind != yaml.MappingNode {
		return keys
	}
	for i := 0; i < len(n.Content); i += 2 {
		keys = append(keys, n.Content[i].Value)
	}
	return keys
}

func findChild(n *yaml.Node, key string) *yaml.Node {
	if n == nil || n.Kind != yaml.MappingNode {
		return nil
	}
	for i := 0; i < len(n.Content); i += 2 {
		if n.Content[i].Value == key {
			return n.Content[i+1]
		}
	}
	return nil
}

func scalarToString(n *yaml.Node) (string, bool) {
	if n == nil || n.Kind != yaml.ScalarNode {
		return "", false
	}
	return n.Value, true
}

// ------------------------- parse workflow -------------------------

func parseWorkflow(path string) *Workflow {
	data, err := os.ReadFile(path)
	if err != nil {
		if os.IsNotExist(err) {
			exitf(5, "workflow file not found: %s", path)
		}
		exitf(5, "cannot read workflow file: %v", err)
	}

	var root yaml.Node
	if err := yaml.Unmarshal(data, &root); err != nil {
		exitf(4, "yaml parse error: %v", err)
	}
	if root.Kind != yaml.DocumentNode || len(root.Content) == 0 {
		exitf(4, "empty yaml document")
	}
	doc := root.Content[0]
	if doc.Kind != yaml.MappingNode {
		exitf(4, "workflow root must be a mapping")
	}

	for _, k := range mapKeys(doc) {
		if _, ok := allowedTopKeys[k]; !ok {
			exitf(4, "unknown top-level key: %s", k)
		}
	}

	wf := &Workflow{Env: map[string]string{}}

	if n := findChild(doc, "version"); n != nil {
		if n.Kind != yaml.ScalarNode {
			exitf(4, "version must be an integer")
		}
		var v int
		if err := n.Decode(&v); err != nil {
			exitf(4, "version must be an integer")
		}
		wf.Version = v
	}

	if n := findChild(doc, "env"); n != nil {
		if n.Kind != yaml.MappingNode {
			exitf(4, "env must be a mapping")
		}
		for i := 0; i < len(n.Content); i += 2 {
			k := n.Content[i].Value
			v, ok := scalarToString(n.Content[i+1])
			if !ok {
				exitf(4, "env[%s] must be a string scalar", k)
			}
			if !identRe.MatchString(k) {
				exitf(4, "invalid env key: %q", k)
			}
			wf.Env[k] = v
		}
	}

	stepsNode := findChild(doc, "steps")
	if stepsNode == nil {
		exitf(4, "workflow must define steps")
	}
	if stepsNode.Kind != yaml.SequenceNode {
		exitf(4, "steps must be a sequence")
	}

	seen := map[string]bool{}
	for i, sn := range stepsNode.Content {
		if sn.Kind != yaml.MappingNode {
			exitf(4, "step #%d must be a mapping", i)
		}
		for _, k := range mapKeys(sn) {
			if _, ok := allowedStepKeys[k]; !ok {
				exitf(4, "step #%d: unknown key %q", i, k)
			}
		}
		st := SrcStep{Retries: 0, TimeoutMs: 0, OnFailure: "halt", Env: map[string]string{}, SrcIndex: i}

		nn := findChild(sn, "name")
		if nn == nil {
			exitf(4, "step #%d: missing name", i)
		}
		nameStr, ok := scalarToString(nn)
		if !ok {
			exitf(4, "step #%d: name must be string", i)
		}
		st.Name = nameStr
		if strings.ContainsAny(st.Name, "[]") {
			exitf(4, "invalid step name: %q", st.Name)
		}
		if !stepNameRe.MatchString(st.Name) {
			exitf(4, "invalid step name: %q", st.Name)
		}
		if seen[st.Name] {
			exitf(3, "duplicate step name: %s", st.Name)
		}
		seen[st.Name] = true

		nn = findChild(sn, "cmd")
		if nn == nil {
			exitf(4, "step %s: missing cmd", st.Name)
		}
		cs, ok := scalarToString(nn)
		if !ok {
			exitf(4, "step %s: cmd must be string", st.Name)
		}
		if cs == "" {
			exitf(4, "step %s: cmd must be non-empty", st.Name)
		}
		if strings.Contains(cs, "\x00") {
			exitf(4, "step %s: cmd contains NUL byte", st.Name)
		}
		st.Cmd = cs

		if nn := findChild(sn, "needs"); nn != nil {
			if nn.Kind != yaml.SequenceNode {
				exitf(4, "step %s: needs must be a list", st.Name)
			}
			for _, c := range nn.Content {
				v, ok := scalarToString(c)
				if !ok {
					exitf(4, "step %s: needs entries must be strings", st.Name)
				}
				st.Needs = append(st.Needs, v)
			}
		}

		if nn := findChild(sn, "env"); nn != nil {
			if nn.Kind != yaml.MappingNode {
				exitf(4, "step %s: env must be mapping", st.Name)
			}
			for i := 0; i < len(nn.Content); i += 2 {
				k := nn.Content[i].Value
				v, ok := scalarToString(nn.Content[i+1])
				if !ok {
					exitf(4, "step %s: env[%s] must be string", st.Name, k)
				}
				if !identRe.MatchString(k) {
					exitf(4, "step %s: invalid env key %q", st.Name, k)
				}
				st.Env[k] = v
				st.EnvKeys = append(st.EnvKeys, k)
			}
		}

		if nn := findChild(sn, "retries"); nn != nil {
			var v int
			if err := nn.Decode(&v); err != nil {
				exitf(4, "step %s: retries must be integer", st.Name)
			}
			if v < 0 {
				exitf(4, "step %s: retries must be >= 0", st.Name)
			}
			st.Retries = v
		}

		if nn := findChild(sn, "timeout_ms"); nn != nil {
			var v int
			if err := nn.Decode(&v); err != nil {
				exitf(4, "step %s: timeout_ms must be integer", st.Name)
			}
			if v < 0 {
				exitf(4, "step %s: timeout_ms must be >= 0", st.Name)
			}
			st.TimeoutMs = v
		}

		if nn := findChild(sn, "on_failure"); nn != nil {
			v, ok := scalarToString(nn)
			if !ok {
				exitf(4, "step %s: on_failure must be string", st.Name)
			}
			if v != "halt" && v != "continue" {
				exitf(4, "step %s: on_failure must be halt or continue", st.Name)
			}
			st.OnFailure = v
		}

		if nn := findChild(sn, "matrix"); nn != nil {
			if nn.Kind != yaml.MappingNode {
				exitf(4, "step %s: matrix must be a mapping", st.Name)
			}
			if len(nn.Content) == 0 {
				exitf(4, "step %s: matrix must not be empty", st.Name)
			}
			for i := 0; i < len(nn.Content); i += 2 {
				axis := nn.Content[i].Value
				if !identRe.MatchString(axis) {
					exitf(4, "step %s: invalid matrix axis %q", st.Name, axis)
				}
				vn := nn.Content[i+1]
				if vn.Kind != yaml.SequenceNode {
					exitf(4, "step %s: matrix axis %s must be a list", st.Name, axis)
				}
				if len(vn.Content) == 0 {
					exitf(4, "step %s: matrix axis %s must have at least one value", st.Name, axis)
				}
				axVals := []string{}
				for _, c := range vn.Content {
					if c.Kind != yaml.ScalarNode {
						exitf(4, "step %s: matrix axis %s values must be scalars", st.Name, axis)
					}
					axVals = append(axVals, c.Value)
				}
				st.Matrix = append(st.Matrix, MatrixAxis{Name: axis, Values: axVals})
			}
			// sort axes alphabetically
			sort.Slice(st.Matrix, func(i, j int) bool { return st.Matrix[i].Name < st.Matrix[j].Name })
		}

		wf.Steps = append(wf.Steps, st)
	}
	return wf
}

// ------------------------- matrix expansion -------------------------

type ExpStep struct {
	Name       string
	Cmd        string
	Needs      []string // resolved to expanded names
	StepEnv    map[string]string
	StepEnvOrd []string
	WFEnv      map[string]string
	Retries    int
	TimeoutMs  int
	OnFailure  string
	MatrixVals map[string]string // axis -> value (if any)
	SrcIndex   int               // position of base step in source
}

type ExpandedGraph struct {
	Steps      []ExpStep
	NameToIdx  map[string]int
	BaseToExp  map[string][]string // base name -> list of expanded names (lex-sorted)
	IsBase     map[string]bool     // names that had a matrix expansion
	WFEnv      map[string]string
}

func buildMatrixCells(st *SrcStep) []map[string]string {
	if len(st.Matrix) == 0 {
		return []map[string]string{nil}
	}
	// Cartesian product with axis order == alphabetical (already sorted).
	// We want the resulting names to be lex-sorted; since we iterate in
	// axis-sorted order and the key order in the name is axis-sorted, the
	// natural iteration order of the product (last axis varying fastest)
	// does NOT necessarily produce lex-sorted names. We'll just sort after.
	cells := []map[string]string{{}}
	for _, ax := range st.Matrix {
		next := []map[string]string{}
		for _, c := range cells {
			for _, v := range ax.Values {
				nc := map[string]string{}
				for k, vv := range c {
					nc[k] = vv
				}
				nc[ax.Name] = v
				next = append(next, nc)
			}
		}
		cells = next
	}
	return cells
}

func cellName(base string, cell map[string]string) string {
	if cell == nil || len(cell) == 0 {
		return base
	}
	keys := make([]string, 0, len(cell))
	for k := range cell {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	parts := make([]string, 0, len(keys))
	for _, k := range keys {
		parts = append(parts, k+"="+cell[k])
	}
	return base + "[" + strings.Join(parts, ",") + "]"
}

func expand(wf *Workflow) *ExpandedGraph {
	eg := &ExpandedGraph{
		NameToIdx: map[string]int{},
		BaseToExp: map[string][]string{},
		IsBase:    map[string]bool{},
		WFEnv:     wf.Env,
	}
	// First pass: build all expanded steps, detect duplicates.
	for _, st := range wf.Steps {
		cells := buildMatrixCells(&st)
		if len(st.Matrix) > 0 {
			eg.IsBase[st.Name] = true
		}
		names := []string{}
		for _, cell := range cells {
			nm := cellName(st.Name, cell)
			if _, dup := eg.NameToIdx[nm]; dup {
				exitf(3, "duplicate step name: %s", nm)
			}
			if _, dup := eg.BaseToExp[nm]; dup {
				exitf(3, "duplicate step name: %s", nm)
			}
			mvals := map[string]string{}
			for k, v := range cell {
				mvals[k] = v
			}
			stEnvCopy := map[string]string{}
			for k, v := range st.Env {
				stEnvCopy[k] = v
			}
			envOrd := append([]string(nil), st.EnvKeys...)
			es := ExpStep{
				Name:       nm,
				Cmd:        st.Cmd,
				StepEnv:    stEnvCopy,
				StepEnvOrd: envOrd,
				WFEnv:      wf.Env,
				Retries:    st.Retries,
				TimeoutMs:  st.TimeoutMs,
				OnFailure:  st.OnFailure,
				MatrixVals: mvals,
				SrcIndex:   st.SrcIndex,
			}
			eg.Steps = append(eg.Steps, es)
			eg.NameToIdx[nm] = len(eg.Steps) - 1
			names = append(names, nm)
		}
		sort.Strings(names)
		if len(st.Matrix) > 0 {
			// base name is an alias; ensure no step collides with it.
			if _, dup := eg.NameToIdx[st.Name]; dup {
				exitf(3, "duplicate step name: %s", st.Name)
			}
			eg.BaseToExp[st.Name] = names
		} else {
			// No matrix: the step's name is also its only "expansion".
			eg.BaseToExp[st.Name] = []string{st.Name}
		}
	}
	// Second pass: resolve Needs by re-walking source steps.
	for _, st := range wf.Steps {
		exps := eg.BaseToExp[st.Name]
		for _, nm := range exps {
			idx := eg.NameToIdx[nm]
			var resolved []string
			seen := map[string]bool{}
			for _, dep := range st.Needs {
				// Try exact expanded name first.
				if _, ok := eg.NameToIdx[dep]; ok {
					if !seen[dep] {
						seen[dep] = true
						resolved = append(resolved, dep)
					}
					continue
				}
				// Try base alias.
				if cells, ok := eg.BaseToExp[dep]; ok && eg.IsBase[dep] {
					for _, c := range cells {
						if !seen[c] {
							seen[c] = true
							resolved = append(resolved, c)
						}
					}
					continue
				}
				// Plain non-matrix step referenced normally already handled.
				if cells, ok := eg.BaseToExp[dep]; ok {
					for _, c := range cells {
						if !seen[c] {
							seen[c] = true
							resolved = append(resolved, c)
						}
					}
					continue
				}
				// Unknown ref: keep it as-is; analyzer will flag.
				if !seen[dep] {
					seen[dep] = true
					resolved = append(resolved, dep)
				}
			}
			eg.Steps[idx].Needs = resolved
		}
	}
	return eg
}

// ------------------------- interpolation -------------------------

func interpolate(s string, resolvers []func(name string) (string, bool)) (string, error) {
	var b strings.Builder
	i := 0
	for i < len(s) {
		c := s[i]
		if c == '$' {
			if i+1 < len(s) && s[i+1] == '$' {
				b.WriteByte('$')
				i += 2
				continue
			}
			if i+1 < len(s) && s[i+1] == '{' {
				// find closing }
				j := i + 2
				for j < len(s) && s[j] != '}' {
					j++
				}
				if j >= len(s) {
					return "", fmt.Errorf("invalid ${ syntax: missing '}'")
				}
				name := s[i+2 : j]
				if !identRe.MatchString(name) {
					return "", fmt.Errorf("invalid variable name: %q", name)
				}
				var val string
				found := false
				for _, r := range resolvers {
					if v, ok := r(name); ok {
						val = v
						found = true
						break
					}
				}
				if !found {
					return "", fmt.Errorf("undefined variable: %s", name)
				}
				b.WriteString(val)
				i = j + 1
				continue
			}
			// bare '$' literal
			b.WriteByte('$')
			i++
			continue
		}
		b.WriteByte(c)
		i++
	}
	return b.String(), nil
}

// Resolve step env by iterating alphabetically and building cross-references.
// Also detects cycles and unknown vars.
func resolveEffective(st *ExpStep, runID string, parentEnv map[string]string) (cmd string, envMap map[string]string, err error) {
	// Builtins
	builtins := map[string]string{
		"FLOWR_STEP":   st.Name,
		"FLOWR_RUN_ID": runID,
	}
	for k, v := range st.MatrixVals {
		builtins["FLOWR_MATRIX_"+k] = v
	}
	// Resolve step env map in alphabetical key order with self-reference allowed.
	keys := make([]string, 0, len(st.StepEnv))
	for k := range st.StepEnv {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	resolved := map[string]string{}
	// Use progressive resolver: when resolving key K, allow access to already-
	// resolved entries in `resolved`, plus wf env, parent env, builtins.
	// Detect cycles by attempting two passes; if an entry fails on both, it's
	// a cycle or an undefined var.
	pending := map[string]string{}
	for _, k := range keys {
		pending[k] = st.StepEnv[k]
	}
	for len(pending) > 0 {
		progressed := false
		for _, k := range keys {
			raw, ok := pending[k]
			if !ok {
				continue
			}
			val, e := interpolate(raw, []func(string) (string, bool){
				func(n string) (string, bool) { v, ok := resolved[n]; return v, ok },
				func(n string) (string, bool) { v, ok := st.WFEnv[n]; return v, ok },
				func(n string) (string, bool) { v, ok := parentEnv[n]; return v, ok },
				func(n string) (string, bool) { v, ok := builtins[n]; return v, ok },
			})
			if e != nil {
				// Could be "undefined variable: X". If X is another pending key, try later.
				msg := e.Error()
				if strings.HasPrefix(msg, "undefined variable: ") {
					missing := strings.TrimPrefix(msg, "undefined variable: ")
					if _, pendingKey := pending[missing]; pendingKey {
						continue
					}
				}
				return "", nil, e
			}
			resolved[k] = val
			delete(pending, k)
			progressed = true
		}
		if !progressed {
			// Cycle detected in the remaining pending keys.
			var rest []string
			for k := range pending {
				rest = append(rest, k)
			}
			sort.Strings(rest)
			return "", nil, fmt.Errorf("cyclic env reference among: %s", strings.Join(rest, ","))
		}
	}
	// Resolve cmd with step-env first, then workflow, then parent, then builtins.
	cmdOut, e := interpolate(st.Cmd, []func(string) (string, bool){
		func(n string) (string, bool) { v, ok := resolved[n]; return v, ok },
		func(n string) (string, bool) { v, ok := st.WFEnv[n]; return v, ok },
		func(n string) (string, bool) { v, ok := parentEnv[n]; return v, ok },
		func(n string) (string, bool) { v, ok := builtins[n]; return v, ok },
	})
	if e != nil {
		return "", nil, e
	}
	if cmdOut == "" {
		return "", nil, fmt.Errorf("cmd is empty after interpolation")
	}
	// Compose final env: parent ∪ wfEnv ∪ resolved step env ∪ builtins.
	out := map[string]string{}
	for k, v := range parentEnv {
		out[k] = v
	}
	// Interpolate workflow env too (with all lower priorities available).
	wfKeys := make([]string, 0, len(st.WFEnv))
	for k := range st.WFEnv {
		wfKeys = append(wfKeys, k)
	}
	sort.Strings(wfKeys)
	for _, k := range wfKeys {
		v, e := interpolate(st.WFEnv[k], []func(string) (string, bool){
			func(n string) (string, bool) { v, ok := out[n]; return v, ok },
			func(n string) (string, bool) { v, ok := parentEnv[n]; return v, ok },
			func(n string) (string, bool) { v, ok := builtins[n]; return v, ok },
		})
		if e != nil {
			return "", nil, e
		}
		out[k] = v
	}
	for k, v := range resolved {
		out[k] = v
	}
	for k, v := range builtins {
		out[k] = v
	}
	return cmdOut, out, nil
}

// ------------------------- graph analysis -------------------------

type issue struct {
	Kind string `json:"kind"`
	Step string `json:"step"`
	Ref  string `json:"ref"`
}

type analysis struct {
	order  [][]string
	cycles [][]string
	issues []issue
}

func findCyclePath(start, cur string, inScc map[string]bool, needs map[string][]string, used map[string]bool, path []string) ([]string, bool) {
	nexts := append([]string(nil), needs[cur]...)
	sort.Strings(nexts)
	for _, nxt := range nexts {
		if !inScc[nxt] {
			continue
		}
		if nxt == start {
			return append([]string(nil), path...), true
		}
		if used[nxt] {
			continue
		}
		used[nxt] = true
		if out, ok := findCyclePath(start, nxt, inScc, needs, used, append(path, nxt)); ok {
			return out, true
		}
		delete(used, nxt)
	}
	return nil, false
}

func analyze(eg *ExpandedGraph) analysis {
	a := analysis{order: [][]string{}, cycles: [][]string{}, issues: []issue{}}
	// unknown dep issues
	for _, st := range eg.Steps {
		for _, d := range st.Needs {
			if _, ok := eg.NameToIdx[d]; !ok {
				a.issues = append(a.issues, issue{Kind: "unknown_dep", Step: st.Name, Ref: d})
			}
		}
	}
	sort.Slice(a.issues, func(i, j int) bool {
		if a.issues[i].Step != a.issues[j].Step {
			return a.issues[i].Step < a.issues[j].Step
		}
		return a.issues[i].Ref < a.issues[j].Ref
	})

	// Build graph only on defined refs.
	indeg := map[string]int{}
	succ := map[string][]string{}
	needs := map[string][]string{}
	for _, st := range eg.Steps {
		if _, ok := indeg[st.Name]; !ok {
			indeg[st.Name] = 0
		}
		needs[st.Name] = []string{}
	}
	for _, st := range eg.Steps {
		for _, d := range st.Needs {
			if _, ok := eg.NameToIdx[d]; !ok {
				continue
			}
			needs[st.Name] = append(needs[st.Name], d)
			indeg[st.Name]++
			succ[d] = append(succ[d], st.Name)
		}
	}
	visited := map[string]bool{}
	remaining := len(eg.Steps)
	for remaining > 0 {
		layer := []string{}
		for name, d := range indeg {
			if !visited[name] && d == 0 {
				layer = append(layer, name)
			}
		}
		if len(layer) == 0 {
			break
		}
		sort.Strings(layer)
		a.order = append(a.order, layer)
		for _, n := range layer {
			visited[n] = true
			remaining--
			for _, s := range succ[n] {
				indeg[s]--
			}
		}
	}
	if remaining > 0 {
		var nodes []string
		for name := range indeg {
			if !visited[name] {
				nodes = append(nodes, name)
			}
		}
		sort.Strings(nodes)
		idxOf := map[string]int{}
		low := map[string]int{}
		onStack := map[string]bool{}
		var stack []string
		idx := 0
		var sccs [][]string
		var strong func(v string)
		strong = func(v string) {
			idxOf[v] = idx
			low[v] = idx
			idx++
			stack = append(stack, v)
			onStack[v] = true
			needList := append([]string(nil), needs[v]...)
			sort.Strings(needList)
			for _, w := range needList {
				if visited[w] {
					continue
				}
				if _, ok := idxOf[w]; !ok {
					strong(w)
					if low[w] < low[v] {
						low[v] = low[w]
					}
				} else if onStack[w] {
					if idxOf[w] < low[v] {
						low[v] = idxOf[w]
					}
				}
			}
			if low[v] == idxOf[v] {
				scc := []string{}
				for {
					w := stack[len(stack)-1]
					stack = stack[:len(stack)-1]
					delete(onStack, w)
					scc = append(scc, w)
					if w == v {
						break
					}
				}
				if len(scc) > 1 {
					sccs = append(sccs, scc)
				} else if len(scc) == 1 {
					for _, s := range needs[scc[0]] {
						if s == scc[0] {
							sccs = append(sccs, scc)
							break
						}
					}
				}
			}
		}
		for _, v := range nodes {
			if _, ok := idxOf[v]; !ok {
				strong(v)
			}
		}
		for _, scc := range sccs {
			inScc := map[string]bool{}
			for _, n := range scc {
				inScc[n] = true
			}
			start := scc[0]
			for _, n := range scc {
				if n < start {
					start = n
				}
			}
			path, ok := findCyclePath(start, start, inScc, needs, map[string]bool{start: true}, []string{start})
			if !ok {
				path = []string{start}
			}
			a.cycles = append(a.cycles, path)
		}
		sort.Slice(a.cycles, func(i, j int) bool {
			li := strings.Join(a.cycles[i], "\x00")
			lj := strings.Join(a.cycles[j], "\x00")
			return li < lj
		})
	}
	return a
}

// ------------------------- inspect cmd -------------------------

func stepsInOrderForInspect(wf *Workflow, eg *ExpandedGraph) []string {
	// For each source step in original order, emit its expanded names
	// (sorted lexicographically) in place.
	out := []string{}
	for _, s := range wf.Steps {
		ex := append([]string(nil), eg.BaseToExp[s.Name]...)
		sort.Strings(ex)
		out = append(out, ex...)
	}
	return out
}

func cmdInspect(args []string) {
	if len(args) != 1 {
		exitf(4, "usage: flowr inspect <workflow.yaml>")
	}
	wf := parseWorkflow(args[0])
	eg := expand(wf)
	a := analyze(eg)
	out := map[string]interface{}{
		"steps":  stepsInOrderForInspect(wf, eg),
		"order":  a.order,
		"cycles": a.cycles,
		"issues": a.issues,
	}
	if out["order"] == nil {
		out["order"] = [][]string{}
	}
	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	_ = enc.Encode(out)

	if len(a.issues) > 0 {
		os.Exit(3)
	}
	if len(a.cycles) > 0 {
		os.Exit(2)
	}
	os.Exit(0)
}

// ------------------------- run cmd -------------------------

type stepResult struct {
	Name       string
	Status     string
	Attempts   int
	ExitCode   *int
	DurationMs int64
	StartedAt  *time.Time
	EndedAt    *time.Time
}

func genRunID() string {
	now := time.Now().UTC().Format("20060102T150405Z")
	buf := make([]byte, 3)
	_, _ = rand.Read(buf)
	return fmt.Sprintf("run-%s-%s", now, hex.EncodeToString(buf))
}

func formatTimePtr(t *time.Time) interface{} {
	if t == nil {
		return nil
	}
	s := t.UTC().Format(rfc3339Milli)
	return s
}

// Event writer - thread-safe, line-buffered.
type eventWriter struct {
	mu sync.Mutex
	f  *os.File
	ts time.Time
}

func (w *eventWriter) nextTS() string {
	now := time.Now().UTC().Truncate(time.Millisecond)
	if !w.ts.IsZero() && !now.After(w.ts) {
		now = w.ts.Add(time.Millisecond)
	}
	w.ts = now
	return now.Format(rfc3339Milli)
}

func (w *eventWriter) write(ev map[string]interface{}) {
	w.mu.Lock()
	defer w.mu.Unlock()
	ev["ts"] = w.nextTS()
	b, _ := json.Marshal(ev)
	w.f.Write(b)
	w.f.Write([]byte("\n"))
	w.f.Sync()
}

func nowTS() string {
	return time.Now().UTC().Format(rfc3339Milli)
}

func parseList(s string) ([]string, error) {
	if s == "" {
		return nil, fmt.Errorf("empty list")
	}
	parts := strings.Split(s, ",")
	out := []string{}
	for _, p := range parts {
		if p == "" {
			return nil, fmt.Errorf("empty entry")
		}
		out = append(out, p)
	}
	return out, nil
}

func cmdRun(args []string) {
	maxPar := 4
	runID := ""
	var wfPath string
	var onlyStep, skipStep []string
	i := 0
	for i < len(args) {
		a := args[i]
		switch {
		case a == "--max-parallel":
			if i+1 >= len(args) {
				exitf(4, "--max-parallel needs a value")
			}
			var v int
			if _, err := fmt.Sscanf(args[i+1], "%d", &v); err != nil || v < 1 {
				exitf(4, "invalid --max-parallel value")
			}
			maxPar = v
			i += 2
		case a == "--run-id":
			if i+1 >= len(args) {
				exitf(4, "--run-id needs a value")
			}
			runID = args[i+1]
			i += 2
		case a == "--only-step":
			if i+1 >= len(args) {
				exitf(4, "--only-step needs a value")
			}
			lst, err := parseList(args[i+1])
			if err != nil {
				exitf(4, "invalid --only-step: %v", err)
			}
			onlyStep = lst
			i += 2
		case a == "--skip-step":
			if i+1 >= len(args) {
				exitf(4, "--skip-step needs a value")
			}
			lst, err := parseList(args[i+1])
			if err != nil {
				exitf(4, "invalid --skip-step: %v", err)
			}
			skipStep = lst
			i += 2
		case strings.HasPrefix(a, "--"):
			exitf(4, "unknown flag %s", a)
		default:
			if wfPath != "" {
				exitf(4, "multiple workflow files")
			}
			wfPath = a
			i++
		}
	}
	if wfPath == "" {
		exitf(4, "usage: flowr run <workflow.yaml> [flags]")
	}

	wf := parseWorkflow(wfPath)
	eg := expand(wf)
	a := analyze(eg)
	if len(a.issues) > 0 {
		exitf(3, "unknown needs references present")
	}
	if len(a.cycles) > 0 {
		exitf(2, "workflow contains a cycle")
	}

	// Validate only/skip names.
	resolveToExp := func(n string) ([]string, bool) {
		if _, ok := eg.NameToIdx[n]; ok {
			return []string{n}, true
		}
		if cells, ok := eg.BaseToExp[n]; ok && eg.IsBase[n] {
			return cells, true
		}
		return nil, false
	}
	onlyExp := map[string]bool{}
	if onlyStep != nil {
		for _, n := range onlyStep {
			ex, ok := resolveToExp(n)
			if !ok {
				exitf(3, "unknown step in --only-step: %s", n)
			}
			for _, e := range ex {
				onlyExp[e] = true
			}
		}
	}
	skipExp := map[string]bool{}
	if skipStep != nil {
		for _, n := range skipStep {
			ex, ok := resolveToExp(n)
			if !ok {
				exitf(3, "unknown step in --skip-step: %s", n)
			}
			for _, e := range ex {
				skipExp[e] = true
			}
		}
	}

	if runID == "" {
		runID = genRunID()
	}
	absWF, err := filepath.Abs(wfPath)
	if err != nil {
		absWF = wfPath
	}
	runDir := filepath.Join(".flowr", "runs", runID)
	stepsDir := filepath.Join(runDir, "steps")
	if err := os.MkdirAll(stepsDir, 0o755); err != nil {
		exitf(1, "cannot create run dir: %v", err)
	}

	// Pre-interpolate each expanded step to catch undefined vars early.
	parentEnv := map[string]string{}
	for _, e := range os.Environ() {
		p := strings.SplitN(e, "=", 2)
		if len(p) == 2 {
			parentEnv[p[0]] = p[1]
		}
	}
	preparedCmd := make([]string, len(eg.Steps))
	preparedEnv := make([]map[string]string, len(eg.Steps))
	for i, st := range eg.Steps {
		c, env, err := resolveEffective(&st, runID, parentEnv)
		if err != nil {
			exitf(4, "%s", err.Error())
		}
		preparedCmd[i] = c
		preparedEnv[i] = env
	}

	// Open events.ndjson.
	evF, err := os.Create(filepath.Join(runDir, "events.ndjson"))
	if err != nil {
		exitf(1, "cannot create events.ndjson: %v", err)
	}
	defer evF.Close()
	ew := &eventWriter{f: evF}
	ew.write(map[string]interface{}{
		"ts":           nowTS(),
		"event":        "run_started",
		"run_id":       runID,
		"max_parallel": maxPar,
	})

	// Build only-closure (transitive deps).
	predsOfExp := map[string][]string{}
	for _, st := range eg.Steps {
		predsOfExp[st.Name] = append([]string(nil), st.Needs...)
	}
	onlyClosure := map[string]bool{}
	if len(onlyExp) > 0 {
		q := []string{}
		for n := range onlyExp {
			q = append(q, n)
		}
		for len(q) > 0 {
			n := q[0]
			q = q[1:]
			if onlyClosure[n] {
				continue
			}
			onlyClosure[n] = true
			for _, p := range predsOfExp[n] {
				if !onlyClosure[p] {
					q = append(q, p)
				}
			}
		}
	}
	// Skip-closure (forward).
	succsOf := map[string][]string{}
	for _, st := range eg.Steps {
		for _, d := range st.Needs {
			succsOf[d] = append(succsOf[d], st.Name)
		}
	}
	skipClosure := map[string]bool{}
	if len(skipExp) > 0 {
		q := []string{}
		for n := range skipExp {
			q = append(q, n)
		}
		for len(q) > 0 {
			n := q[0]
			q = q[1:]
			if skipClosure[n] {
				continue
			}
			skipClosure[n] = true
			for _, s := range succsOf[n] {
				if !skipClosure[s] {
					q = append(q, s)
				}
			}
		}
	}

	// Initial status.
	status := map[string]string{}
	results := map[string]*stepResult{}
	skipReason := map[string]string{}
	for _, st := range eg.Steps {
		status[st.Name] = "pending"
		results[st.Name] = &stepResult{Name: st.Name, Status: "pending"}
		// Force-skip if --only-step and not in closure, or --skip-step closure.
		if len(onlyClosure) > 0 && !onlyClosure[st.Name] {
			status[st.Name] = "skipped"
			results[st.Name].Status = "skipped"
			skipReason[st.Name] = "cancelled"
		}
		if skipClosure[st.Name] {
			status[st.Name] = "skipped"
			results[st.Name].Status = "skipped"
			skipReason[st.Name] = "cancelled"
		}
	}

	// remainingDeps / dependents
	remainingDeps := map[string]map[string]bool{}
	dependents := map[string][]string{}
	for _, st := range eg.Steps {
		rs := map[string]bool{}
		for _, d := range st.Needs {
			rs[d] = true
			dependents[d] = append(dependents[d], st.Name)
		}
		remainingDeps[st.Name] = rs
	}

	ctxRun, cancelRun := context.WithCancel(context.Background())
	defer cancelRun()
	sigCh := make(chan os.Signal, 1)
	signal.Notify(sigCh, os.Interrupt, syscall.SIGTERM)
	defer signal.Stop(sigCh)
	var mu sync.Mutex
	done := make(chan string, len(eg.Steps))
	running := 0
	halted := false
	orderAttempted := []string{}
	startedAt := time.Now().UTC()

	// Track process groups for graceful cancel.
	runningProcs := map[string]*procHandleStub{}

	beginHalting := func() {
		if halted {
			return
		}
		halted = true
		cancelRun()
		toTerm := []*procHandleStub{}
		for _, ph := range runningProcs {
			toTerm = append(toTerm, ph)
		}
		sort.Slice(toTerm, func(i, j int) bool {
			return toTerm[i].pgid < toTerm[j].pgid
		})
		for _, ph := range toTerm {
			_ = syscall.Kill(-ph.pgid, syscall.SIGTERM)
		}
		go func(procs []*procHandleStub) {
			time.Sleep(500 * time.Millisecond)
			for _, ph := range procs {
				_ = syscall.Kill(-ph.pgid, syscall.SIGKILL)
			}
		}(toTerm)
		pend := []string{}
		for n, s := range status {
			if s == "pending" {
				pend = append(pend, n)
			}
		}
		sort.Strings(pend)
		for _, n := range pend {
			status[n] = "cancelled"
			results[n].Status = "cancelled"
			ew.write(map[string]interface{}{
				"ts":     nowTS(),
				"event":  "step_skipped",
				"step":   n,
				"reason": "cancelled",
			})
		}
	}

	skipSubtree := func(root string, reason string) {
		queue := []string{root}
		for len(queue) > 0 {
			n := queue[0]
			queue = queue[1:]
			for _, ch := range dependents[n] {
				if status[ch] == "pending" {
					status[ch] = "skipped"
					results[ch].Status = "skipped"
					skipReason[ch] = reason
					ew.write(map[string]interface{}{
						"ts":     nowTS(),
						"event":  "step_skipped",
						"step":   ch,
						"reason": reason,
					})
					queue = append(queue, ch)
				}
			}
		}
	}

	startStep := func(name string) {
		idx := eg.NameToIdx[name]
		st := &eg.Steps[idx]
		results[name].Status = "running"
		status[name] = "running"
		orderAttempted = append(orderAttempted, name)

		go func() {
			r := runExpStep(ctxRun, st, preparedCmd[idx], preparedEnv[idx], runDir, ew, &mu, runningProcs)
			mu.Lock()
			*results[name] = r
			status[name] = r.Status
			mu.Unlock()
			done <- name
		}()
	}

	// Emit step_skipped events for the initially-skipped steps (from --only/--skip)
	// in lex order for determinism.
	{
		initSkipped := []string{}
		for n, s := range status {
			if s == "skipped" {
				initSkipped = append(initSkipped, n)
			}
		}
		sort.Strings(initSkipped)
		for _, n := range initSkipped {
			ew.write(map[string]interface{}{
				"ts":     nowTS(),
				"event":  "step_skipped",
				"step":   n,
				"reason": skipReason[n],
			})
		}
	}

	// Scheduling loop.
	for {
		mu.Lock()
		allTerm := true
		for _, s := range status {
			if s == "pending" || s == "running" {
				allTerm = false
				break
			}
		}
		if allTerm {
			mu.Unlock()
			break
		}
		if !halted {
			ready := []string{}
			for _, st := range eg.Steps {
				if status[st.Name] != "pending" {
					continue
				}
				ok := true
				for d := range remainingDeps[st.Name] {
					if status[d] != "ok" {
						ok = false
						break
					}
				}
				if ok {
					ready = append(ready, st.Name)
				}
			}
			sort.Strings(ready)
			for _, name := range ready {
				if running >= maxPar {
					break
				}
				running++
				startStep(name)
			}
		}
		mu.Unlock()

		var name string
		select {
		case name = <-done:
		case <-sigCh:
			mu.Lock()
			beginHalting()
			mu.Unlock()
			continue
		}
		mu.Lock()
		running--
		r := results[name]
		idx := eg.NameToIdx[name]
		st := &eg.Steps[idx]
		if r.Status == "ok" {
			// proceed
		} else {
			if st.OnFailure == "halt" {
				beginHalting()
			} else {
				// continue: skip only transitive dependents.
				skipSubtree(name, "dependency_failed")
			}
		}
		mu.Unlock()
	}
	endedAt := time.Now().UTC()

	// Determine global status.
	globalStatus := "ok"
	for _, r := range results {
		if r.Status == "failed" || r.Status == "cancelled" {
			globalStatus = "failed"
			break
		}
	}

	// Write meta.json for each step.
	for _, st := range eg.Steps {
		r := results[st.Name]
		dir := filepath.Join(stepsDir, st.Name)
		_ = os.MkdirAll(dir, 0o755)
		meta := buildStepEntry(st.Name, r, true)
		b, _ := json.MarshalIndent(meta, "", "  ")
		_ = os.WriteFile(filepath.Join(dir, "meta.json"), b, 0o644)
	}
	// Build report.
	stepsOut := map[string]interface{}{}
	for _, st := range eg.Steps {
		r := results[st.Name]
		stepsOut[st.Name] = buildStepEntry(st.Name, r, false)
	}
	report := map[string]interface{}{
		"run_id":            runID,
		"workflow_file":     absWF,
		"started_at":        startedAt.Format(rfc3339Milli),
		"ended_at":          endedAt.Format(rfc3339Milli),
		"total_duration_ms": endedAt.Sub(startedAt).Milliseconds(),
		"max_parallel":      maxPar,
		"status":            globalStatus,
		"steps":             stepsOut,
		"order_attempted":   orderAttempted,
	}
	b, _ := json.MarshalIndent(report, "", "  ")
	_ = os.WriteFile(filepath.Join(runDir, "report.json"), b, 0o644)

	ew.write(map[string]interface{}{
		"ts":                nowTS(),
		"event":             "run_finished",
		"status":            globalStatus,
		"total_duration_ms": endedAt.Sub(startedAt).Milliseconds(),
	})

	if globalStatus == "ok" {
		os.Exit(0)
	}
	os.Exit(1)
}

func buildStepEntry(name string, r *stepResult, withName bool) map[string]interface{} {
	entry := map[string]interface{}{
		"status":      r.Status,
		"attempts":    r.Attempts,
		"exit_code":   r.ExitCode,
		"duration_ms": r.DurationMs,
		"started_at":  formatTimePtr(r.StartedAt),
		"ended_at":    formatTimePtr(r.EndedAt),
	}
	if r.Status == "skipped" || r.Status == "cancelled" {
		entry["attempts"] = 0
		entry["exit_code"] = nil
		entry["duration_ms"] = 0
		entry["started_at"] = nil
		entry["ended_at"] = nil
	}
	if withName {
		entry["name"] = name
	}
	return entry
}

// ------------------------- step execution -------------------------

func runExpStep(ctx context.Context, st *ExpStep, cmdStr string, envMap map[string]string, runDir string, ew *eventWriter, mu *sync.Mutex, runningProcs map[string]*procHandleStub) stepResult {
	r := stepResult{Name: st.Name, Status: "failed", Attempts: 0}
	stepDir := filepath.Join(runDir, "steps", st.Name)
	_ = os.MkdirAll(stepDir, 0o755)
	started := time.Now().UTC()
	r.StartedAt = &started
	var finalExit int
	maxAttempts := st.Retries + 1
	for attempt := 1; attempt <= maxAttempts; attempt++ {
		r.Attempts = attempt
		if attempt > 1 {
			select {
			case <-ctx.Done():
				ended := time.Now().UTC()
				r.EndedAt = &ended
				r.DurationMs = ended.Sub(started).Milliseconds()
				ec := finalExit
				r.ExitCode = &ec
				return r
			case <-time.After(100 * time.Millisecond):
			}
		}
		stdoutF, err1 := os.Create(filepath.Join(stepDir, "stdout"))
		stderrF, err2 := os.Create(filepath.Join(stepDir, "stderr"))
		if err1 != nil || err2 != nil {
			finalExit = 126
			break
		}

		ew.write(map[string]interface{}{
			"ts":      nowTS(),
			"event":   "step_started",
			"step":    st.Name,
			"attempt": attempt,
		})
		atStart := time.Now()

		// Custom timeout handling to implement SIGTERM+grace+SIGKILL.
		// We don't use CommandContext so we can control signals.
		cmd := exec.Command("bash", "-lc", cmdStr)
		cmd.Stdout = stdoutF
		cmd.Stderr = stderrF
		cmd.SysProcAttr = &syscall.SysProcAttr{Setpgid: true}
		envList := make([]string, 0, len(envMap))
		for k, v := range envMap {
			envList = append(envList, k+"="+v)
		}
		cmd.Env = envList

		if err := cmd.Start(); err != nil {
			stdoutF.Close()
			stderrF.Close()
			finalExit = 1
			ew.write(map[string]interface{}{
				"ts":          nowTS(),
				"event":       "step_finished",
				"step":        st.Name,
				"attempt":     attempt,
				"status":      "failed",
				"exit_code":   1,
				"duration_ms": time.Since(atStart).Milliseconds(),
			})
			continue
		}
		pgid, _ := syscall.Getpgid(cmd.Process.Pid)

		mu.Lock()
		runningProcs[st.Name] = &procHandleStub{pgid: pgid, proc: cmd.Process}
		mu.Unlock()

		// Waiter goroutine.
		waitDone := make(chan error, 1)
		go func() { waitDone <- cmd.Wait() }()

		timedOut := false
		cancelled := false
		// Build timeout channel
		var tOut <-chan time.Time
		if st.TimeoutMs > 0 {
			tOut = time.After(time.Duration(st.TimeoutMs) * time.Millisecond)
		}
		var runErr error
	waitLoop:
		for {
			select {
			case runErr = <-waitDone:
				break waitLoop
			case <-tOut:
				timedOut = true
				_ = syscall.Kill(-pgid, syscall.SIGTERM)
				// grace
				select {
				case runErr = <-waitDone:
					break waitLoop
				case <-time.After(500 * time.Millisecond):
					_ = syscall.Kill(-pgid, syscall.SIGKILL)
					runErr = <-waitDone
					break waitLoop
				}
			case <-ctx.Done():
				cancelled = true
				_ = syscall.Kill(-pgid, syscall.SIGTERM)
				select {
				case runErr = <-waitDone:
					break waitLoop
				case <-time.After(500 * time.Millisecond):
					_ = syscall.Kill(-pgid, syscall.SIGKILL)
					runErr = <-waitDone
					break waitLoop
				}
			}
		}
		mu.Lock()
		delete(runningProcs, st.Name)
		mu.Unlock()
		_ = stdoutF.Close()
		_ = stderrF.Close()

		exitCode := 0
		if runErr != nil {
			if ee, ok := runErr.(*exec.ExitError); ok {
				exitCode = ee.ExitCode()
				if exitCode < 0 {
					exitCode = 137
				}
			} else {
				exitCode = 1
			}
		}
		if timedOut {
			exitCode = 124
		}
		finalExit = exitCode
		attemptDur := time.Since(atStart).Milliseconds()
		evStatus := "failed"
		if exitCode == 0 && !timedOut && !cancelled {
			evStatus = "ok"
		} else if timedOut {
			evStatus = "timeout"
		}
		ew.write(map[string]interface{}{
			"ts":          nowTS(),
			"event":       "step_finished",
			"step":        st.Name,
			"attempt":     attempt,
			"status":      evStatus,
			"exit_code":   exitCode,
			"duration_ms": attemptDur,
		})
		if exitCode == 0 && !timedOut && !cancelled {
			ended := time.Now().UTC()
			r.EndedAt = &ended
			r.DurationMs = ended.Sub(started).Milliseconds()
			r.Status = "ok"
			ec := exitCode
			r.ExitCode = &ec
			return r
		}
		if cancelled || ctx.Err() != nil {
			break
		}
	}
	ended := time.Now().UTC()
	r.EndedAt = &ended
	r.DurationMs = ended.Sub(started).Milliseconds()
	ec := finalExit
	r.ExitCode = &ec
	r.Status = "failed"
	return r
}

// procHandleStub is shared between scheduler and step-runner.
type procHandleStub struct {
	pgid int
	proc *os.Process
}

// ------------------------- main -------------------------

func main() {
	if len(os.Args) < 2 {
		exitf(4, "usage: flowr <run|inspect> ...")
	}
	switch os.Args[1] {
	case "run":
		cmdRun(os.Args[2:])
	case "inspect":
		cmdInspect(os.Args[2:])
	default:
		exitf(4, "unknown subcommand: %s", os.Args[1])
	}
}
GO_EOF

cd /app
go build -o /usr/local/bin/flowr ./cmd/flowr
echo "flowr built at /usr/local/bin/flowr"
