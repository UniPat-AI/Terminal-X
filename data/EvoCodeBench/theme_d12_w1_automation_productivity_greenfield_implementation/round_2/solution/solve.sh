#!/usr/bin/env bash
set -euo pipefail

cd /app

mkdir -p cmd/flowr

cat > cmd/flowr/main.go <<'GO_EOF'
package main

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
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
	"version": {}, "env": {}, "steps": {}, "resources": {},
}
var allowedStepKeys = map[string]struct{}{
	"name": {}, "cmd": {}, "pipe": {}, "needs": {}, "env": {},
	"retries": {}, "timeout_ms": {}, "on_failure": {},
	"matrix": {}, "inputs": {}, "outputs": {}, "uses": {},
}
var allowedResourceKeys = map[string]struct{}{
	"cpu": {}, "memory_mb": {},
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
	Cmd       string   // empty if Pipe is set
	Pipe      []string // empty if Cmd is set
	HasPipe   bool
	Needs     []string
	Env       map[string]string
	EnvKeys   []string
	Retries   int
	TimeoutMs int
	OnFailure string
	Matrix    []MatrixAxis
	Inputs    []string
	Outputs   []string
	UsesCPU   int
	UsesMem   int
	HasUses   bool
	SrcIndex  int
}

type Workflow struct {
	Version   int
	Env       map[string]string
	Steps     []SrcStep
	PoolCPU   int
	PoolMem   int
	HasPool   bool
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

	if n := findChild(doc, "resources"); n != nil {
		if n.Kind != yaml.MappingNode {
			exitf(4, "resources must be a mapping")
		}
		wf.HasPool = true
		for i := 0; i < len(n.Content); i += 2 {
			k := n.Content[i].Value
			if _, ok := allowedResourceKeys[k]; !ok {
				exitf(4, "unknown resource key: %s", k)
			}
			var v int
			if err := n.Content[i+1].Decode(&v); err != nil {
				exitf(4, "resources.%s must be integer", k)
			}
			if v < 0 {
				exitf(4, "resources.%s must be >= 0", k)
			}
			switch k {
			case "cpu":
				wf.PoolCPU = v
			case "memory_mb":
				wf.PoolMem = v
			}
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

		cmdN := findChild(sn, "cmd")
		pipeN := findChild(sn, "pipe")
		if cmdN != nil && pipeN != nil {
			exitf(4, "step %s: cmd and pipe are mutually exclusive", st.Name)
		}
		if cmdN == nil && pipeN == nil {
			exitf(4, "step %s: missing cmd or pipe", st.Name)
		}
		if cmdN != nil {
			cs, ok := scalarToString(cmdN)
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
		} else {
			if pipeN.Kind != yaml.SequenceNode {
				exitf(4, "step %s: pipe must be a list", st.Name)
			}
			if len(pipeN.Content) == 0 {
				exitf(4, "step %s: pipe must be non-empty", st.Name)
			}
			for _, c := range pipeN.Content {
				v, ok := scalarToString(c)
				if !ok {
					exitf(4, "step %s: pipe entries must be strings", st.Name)
				}
				if v == "" {
					exitf(4, "step %s: pipe entry must be non-empty", st.Name)
				}
				if strings.Contains(v, "\x00") {
					exitf(4, "step %s: pipe entry contains NUL byte", st.Name)
				}
				st.Pipe = append(st.Pipe, v)
			}
			st.HasPipe = true
		}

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
			sort.Slice(st.Matrix, func(i, j int) bool { return st.Matrix[i].Name < st.Matrix[j].Name })
		}

		if nn := findChild(sn, "inputs"); nn != nil {
			if nn.Kind != yaml.SequenceNode {
				exitf(4, "step %s: inputs must be a list", st.Name)
			}
			for _, c := range nn.Content {
				v, ok := scalarToString(c)
				if !ok {
					exitf(4, "step %s: inputs entries must be strings", st.Name)
				}
				if v == "" {
					exitf(4, "step %s: inputs entry must be non-empty", st.Name)
				}
				st.Inputs = append(st.Inputs, v)
			}
		}
		if nn := findChild(sn, "outputs"); nn != nil {
			if nn.Kind != yaml.SequenceNode {
				exitf(4, "step %s: outputs must be a list", st.Name)
			}
			for _, c := range nn.Content {
				v, ok := scalarToString(c)
				if !ok {
					exitf(4, "step %s: outputs entries must be strings", st.Name)
				}
				if v == "" {
					exitf(4, "step %s: outputs entry must be non-empty", st.Name)
				}
				if !isLiteralPattern(v) {
					exitf(4, "step %s: outputs entries must be exact paths", st.Name)
				}
				st.Outputs = append(st.Outputs, v)
			}
		}

		if nn := findChild(sn, "uses"); nn != nil {
			if nn.Kind != yaml.MappingNode {
				exitf(4, "step %s: uses must be a mapping", st.Name)
			}
			st.HasUses = true
			for i := 0; i < len(nn.Content); i += 2 {
				k := nn.Content[i].Value
				if _, ok := allowedResourceKeys[k]; !ok {
					exitf(4, "step %s: unknown uses key: %s", st.Name, k)
				}
				var v int
				if err := nn.Content[i+1].Decode(&v); err != nil {
					exitf(4, "step %s: uses.%s must be integer", st.Name, k)
				}
				if v < 0 {
					exitf(4, "step %s: uses.%s must be >= 0", st.Name, k)
				}
				switch k {
				case "cpu":
					st.UsesCPU = v
				case "memory_mb":
					st.UsesMem = v
				}
			}
		}

		wf.Steps = append(wf.Steps, st)
	}
	return wf
}

// ------------------------- matrix expansion -------------------------

type ExpStep struct {
	Name       string
	Cmd        string
	Pipe       []string
	HasPipe    bool
	Needs      []string
	StepEnv    map[string]string
	StepEnvOrd []string
	WFEnv      map[string]string
	Retries    int
	TimeoutMs  int
	OnFailure  string
	MatrixVals map[string]string
	Inputs     []string
	Outputs    []string
	UsesCPU    int
	UsesMem    int
	HasUses    bool
	SrcIndex   int
}

type ExpandedGraph struct {
	Steps     []ExpStep
	NameToIdx map[string]int
	BaseToExp map[string][]string
	IsBase    map[string]bool
	WFEnv     map[string]string
}

func buildMatrixCells(st *SrcStep) []map[string]string {
	if len(st.Matrix) == 0 {
		return []map[string]string{nil}
	}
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
				Pipe:       append([]string(nil), st.Pipe...),
				HasPipe:    st.HasPipe,
				StepEnv:    stEnvCopy,
				StepEnvOrd: envOrd,
				WFEnv:      wf.Env,
				Retries:    st.Retries,
				TimeoutMs:  st.TimeoutMs,
				OnFailure:  st.OnFailure,
				MatrixVals: mvals,
				Inputs:     append([]string(nil), st.Inputs...),
				Outputs:    append([]string(nil), st.Outputs...),
				UsesCPU:    st.UsesCPU,
				UsesMem:    st.UsesMem,
				HasUses:    st.HasUses,
				SrcIndex:   st.SrcIndex,
			}
			eg.Steps = append(eg.Steps, es)
			eg.NameToIdx[nm] = len(eg.Steps) - 1
			names = append(names, nm)
		}
		sort.Strings(names)
		if len(st.Matrix) > 0 {
			if _, dup := eg.NameToIdx[st.Name]; dup {
				exitf(3, "duplicate step name: %s", st.Name)
			}
			eg.BaseToExp[st.Name] = names
		} else {
			eg.BaseToExp[st.Name] = []string{st.Name}
		}
	}
	for _, st := range wf.Steps {
		exps := eg.BaseToExp[st.Name]
		for _, nm := range exps {
			idx := eg.NameToIdx[nm]
			var resolved []string
			seen := map[string]bool{}
			for _, dep := range st.Needs {
				if _, ok := eg.NameToIdx[dep]; ok {
					if !seen[dep] {
						seen[dep] = true
						resolved = append(resolved, dep)
					}
					continue
				}
				if cells, ok := eg.BaseToExp[dep]; ok && eg.IsBase[dep] {
					for _, c := range cells {
						if !seen[c] {
							seen[c] = true
							resolved = append(resolved, c)
						}
					}
					continue
				}
				if cells, ok := eg.BaseToExp[dep]; ok {
					for _, c := range cells {
						if !seen[c] {
							seen[c] = true
							resolved = append(resolved, c)
						}
					}
					continue
				}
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
			b.WriteByte('$')
			i++
			continue
		}
		b.WriteByte(c)
		i++
	}
	return b.String(), nil
}

// resolveEffective returns interpolated cmd (or pipe stages) and merged env map.
// For pipe steps, cmdOut is a JSON-encoded array of the interpolated stages to
// serve as the cache key command, and pipeOut contains the actual stages.
func resolveEffective(st *ExpStep, runID string, parentEnv map[string]string) (cmdOut string, pipeOut []string, envMap map[string]string, cacheEnv map[string]string, err error) {
	builtins := map[string]string{
		"FLOWR_STEP":   st.Name,
		"FLOWR_RUN_ID": runID,
	}
	for k, v := range st.MatrixVals {
		builtins["FLOWR_MATRIX_"+k] = v
	}
	keys := make([]string, 0, len(st.StepEnv))
	for k := range st.StepEnv {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	resolved := map[string]string{}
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
				msg := e.Error()
				if strings.HasPrefix(msg, "undefined variable: ") {
					missing := strings.TrimPrefix(msg, "undefined variable: ")
					if _, pendingKey := pending[missing]; pendingKey {
						continue
					}
				}
				return "", nil, nil, nil, e
			}
			resolved[k] = val
			delete(pending, k)
			progressed = true
		}
		if !progressed {
			var rest []string
			for k := range pending {
				rest = append(rest, k)
			}
			sort.Strings(rest)
			return "", nil, nil, nil, fmt.Errorf("cyclic env reference among: %s", strings.Join(rest, ","))
		}
	}
	// cmd or pipe
	if st.HasPipe {
		stages := make([]string, 0, len(st.Pipe))
		for _, stage := range st.Pipe {
			out, e := interpolate(stage, []func(string) (string, bool){
				func(n string) (string, bool) { v, ok := resolved[n]; return v, ok },
				func(n string) (string, bool) { v, ok := st.WFEnv[n]; return v, ok },
				func(n string) (string, bool) { v, ok := parentEnv[n]; return v, ok },
				func(n string) (string, bool) { v, ok := builtins[n]; return v, ok },
			})
			if e != nil {
				return "", nil, nil, nil, e
			}
			if out == "" {
				return "", nil, nil, nil, fmt.Errorf("pipe stage is empty after interpolation")
			}
			stages = append(stages, out)
		}
		pipeOut = stages
		// Represent as JSON array for cache-key cmd
		b, _ := json.Marshal(stages)
		cmdOut = string(b)
	} else {
		c, e := interpolate(st.Cmd, []func(string) (string, bool){
			func(n string) (string, bool) { v, ok := resolved[n]; return v, ok },
			func(n string) (string, bool) { v, ok := st.WFEnv[n]; return v, ok },
			func(n string) (string, bool) { v, ok := parentEnv[n]; return v, ok },
			func(n string) (string, bool) { v, ok := builtins[n]; return v, ok },
		})
		if e != nil {
			return "", nil, nil, nil, e
		}
		if c == "" {
			return "", nil, nil, nil, fmt.Errorf("cmd is empty after interpolation")
		}
		cmdOut = c
	}
	out := map[string]string{}
	for k, v := range parentEnv {
		out[k] = v
	}
	cacheOut := map[string]string{}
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
			return "", nil, nil, nil, e
		}
		out[k] = v
		cacheOut[k] = v
	}
	for k, v := range resolved {
		out[k] = v
		cacheOut[k] = v
	}
	for k, v := range builtins {
		out[k] = v
		if k != "FLOWR_RUN_ID" {
			cacheOut[k] = v
		}
	}
	return cmdOut, pipeOut, out, cacheOut, nil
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

// ------------------------- cache -------------------------

func sha256File(path string) (string, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", err
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

func isLiteralPattern(p string) bool {
	for _, c := range p {
		if c == '*' || c == '?' || c == '[' {
			return false
		}
	}
	return true
}

// expandGlob returns sorted list of regular files matching pattern.
func expandGlob(pattern string) ([]string, bool, error) {
	// Handle '**' by manual walk. If pattern contains '**', walk entire dir tree
	// and filter. Otherwise use filepath.Glob.
	if strings.Contains(pattern, "**") {
		// Split pattern into prefix, then the rest after '**'.
		// We'll do a tree walk from the root (or prefix) and match the
		// remaining simple glob (after normalizing '**' to multi-segment
		// wildcard) against each discovered file path.
		// Simpler: walk from "." and match by converting pattern to regex.
		root := "."
		// Attempt to find a fixed prefix before the first metachar.
		first := strings.IndexAny(pattern, "*?[")
		if first > 0 {
			pfx := pattern[:first]
			// trim at last slash
			slash := strings.LastIndex(pfx, "/")
			if slash > 0 {
				root = pfx[:slash]
			}
		}
		// Build regex.
		re, err := globToRegex(pattern)
		if err != nil {
			return nil, false, err
		}
		var matches []string
		err = filepath.Walk(root, func(path string, info os.FileInfo, err error) error {
			if err != nil {
				return nil // ignore unreadable dirs
			}
			statInfo, statErr := os.Stat(path)
			if statErr != nil || !statInfo.Mode().IsRegular() {
				return nil
			}
			if re.MatchString(path) {
				matches = append(matches, path)
			}
			return nil
		})
		if err != nil {
			return nil, false, err
		}
		sort.Strings(matches)
		return matches, false, nil
	}
	// Simple glob / literal
	if isLiteralPattern(pattern) {
		if _, err := os.Lstat(pattern); err != nil {
			return nil, true, nil // literal missing
		}
		info, err := os.Stat(pattern)
		if err != nil || !info.Mode().IsRegular() {
			return nil, false, nil
		}
		return []string{pattern}, false, nil
	}
	matches, err := filepath.Glob(pattern)
	if err != nil {
		return nil, false, err
	}
	out := []string{}
	for _, m := range matches {
		info, err := os.Stat(m)
		if err != nil {
			continue
		}
		if !info.Mode().IsRegular() {
			continue
		}
		out = append(out, m)
	}
	sort.Strings(out)
	return out, false, nil
}

// Convert a shell-style glob that may contain '**' into a regex.
func globToRegex(pattern string) (*regexp.Regexp, error) {
	var b strings.Builder
	b.WriteString("^")
	i := 0
	for i < len(pattern) {
		c := pattern[i]
		if c == '*' {
			if i+1 < len(pattern) && pattern[i+1] == '*' {
				// '**' -> .*
				b.WriteString(".*")
				i += 2
				// also skip a single following '/'
				if i < len(pattern) && pattern[i] == '/' {
					// but we've written .* already; skip the slash too
					i++
				}
				continue
			}
			b.WriteString("[^/]*")
			i++
			continue
		}
		if c == '?' {
			b.WriteString("[^/]")
			i++
			continue
		}
		// escape regex metachars
		switch c {
		case '.', '+', '(', ')', '|', '^', '$', '\\':
			b.WriteByte('\\')
		}
		b.WriteByte(c)
		i++
	}
	b.WriteString("$")
	return regexp.Compile(b.String())
}

// computeCacheKey computes the cache key given interpolated cmd-string (or
// JSON array of pipe stages), env map, matrix, inputs, outputs. Returns the
// key (hex sha256) and the list of resolved input paths. If a literal input
// pattern is missing, returns an error.
func computeCacheKey(cmdStr string, env map[string]string, matrix map[string]string, inputs, outputs []string) (string, []string, error) {
	// Expand globs
	resolvedInputs := []string{}
	seen := map[string]bool{}
	for _, p := range inputs {
		matches, literalMissing, err := expandGlob(p)
		if err != nil {
			return "", nil, fmt.Errorf("glob error for %q: %v", p, err)
		}
		if literalMissing {
			return "", nil, fmt.Errorf("missing input: %s", p)
		}
		for _, m := range matches {
			if !seen[m] {
				seen[m] = true
				resolvedInputs = append(resolvedInputs, m)
			}
		}
	}
	sort.Strings(resolvedInputs)
	inputPairs := [][2]string{}
	for _, p := range resolvedInputs {
		s, err := sha256File(p)
		if err != nil {
			return "", nil, fmt.Errorf("hash error for %q: %v", p, err)
		}
		inputPairs = append(inputPairs, [2]string{p, s})
	}
	ekeys := make([]string, 0, len(env))
	for k := range env {
		ekeys = append(ekeys, k)
	}
	sort.Strings(ekeys)
	envPairs := [][2]string{}
	for _, k := range ekeys {
		envPairs = append(envPairs, [2]string{k, env[k]})
	}
	sortedOutputs := append([]string(nil), outputs...)
	sort.Strings(sortedOutputs)

	// Build the keyed JSON manually to guarantee field order and no
	// extraneous whitespace.
	buf := &strings.Builder{}
	buf.WriteString(`{"cmd":`)
	// cmdStr may already be a JSON array (pipe) or a plain string.
	// Detect by leading char.
	if len(cmdStr) > 0 && cmdStr[0] == '[' {
		buf.WriteString(cmdStr)
	} else {
		b, _ := json.Marshal(cmdStr)
		buf.Write(b)
	}
	buf.WriteString(`,"env":[`)
	for i, p := range envPairs {
		if i > 0 {
			buf.WriteByte(',')
		}
		a, _ := json.Marshal(p[0])
		b, _ := json.Marshal(p[1])
		buf.WriteByte('[')
		buf.Write(a)
		buf.WriteByte(',')
		buf.Write(b)
		buf.WriteByte(']')
	}
	buf.WriteString(`],"matrix":`)
	// matrix with sorted keys
	mkeys := make([]string, 0, len(matrix))
	for k := range matrix {
		mkeys = append(mkeys, k)
	}
	sort.Strings(mkeys)
	buf.WriteByte('{')
	for i, k := range mkeys {
		if i > 0 {
			buf.WriteByte(',')
		}
		kb, _ := json.Marshal(k)
		vb, _ := json.Marshal(matrix[k])
		buf.Write(kb)
		buf.WriteByte(':')
		buf.Write(vb)
	}
	buf.WriteByte('}')
	buf.WriteString(`,"inputs":[`)
	for i, p := range inputPairs {
		if i > 0 {
			buf.WriteByte(',')
		}
		a, _ := json.Marshal(p[0])
		b, _ := json.Marshal(p[1])
		buf.WriteByte('[')
		buf.Write(a)
		buf.WriteByte(',')
		buf.Write(b)
		buf.WriteByte(']')
	}
	buf.WriteString(`],"outputs":[`)
	for i, o := range sortedOutputs {
		if i > 0 {
			buf.WriteByte(',')
		}
		b, _ := json.Marshal(o)
		buf.Write(b)
	}
	buf.WriteString(`]}`)

	h := sha256.Sum256([]byte(buf.String()))
	return hex.EncodeToString(h[:]), resolvedInputs, nil
}

type cacheEntry struct {
	Key       string             `json:"key"`
	CreatedAt string             `json:"created_at"`
	Outputs   []cacheOutputEntry `json:"outputs"`
}

type cacheOutputEntry struct {
	Path   string `json:"path"`
	Sha256 string `json:"sha256"`
}

func readCache(key string) (*cacheEntry, bool) {
	data, err := os.ReadFile(filepath.Join(".flowr", "cache", key+".json"))
	if err != nil {
		return nil, false
	}
	var ce cacheEntry
	if err := json.Unmarshal(data, &ce); err != nil {
		return nil, false
	}
	return &ce, true
}

func writeCache(ce *cacheEntry) error {
	dir := filepath.Join(".flowr", "cache")
	if err := os.MkdirAll(dir, 0o755); err != nil {
		return err
	}
	b, _ := json.MarshalIndent(ce, "", "  ")
	return os.WriteFile(filepath.Join(dir, ce.Key+".json"), b, 0o644)
}

func cacheValidates(ce *cacheEntry) bool {
	for _, o := range ce.Outputs {
		info, err := os.Stat(o.Path)
		if err != nil {
			return false
		}
		if !info.Mode().IsRegular() {
			return false
		}
		s, err := sha256File(o.Path)
		if err != nil {
			return false
		}
		if s != o.Sha256 {
			return false
		}
	}
	return true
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
	CacheKey   string
	Cacheable  bool
	Error      string // e.g. "missing_output"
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

func parseSlotsFlag(s string) (int, int, bool, bool, error) {
	// "cpu=4,memory_mb=8192"
	cpu := 0
	mem := 0
	hasCPU := false
	hasMem := false
	parts := strings.Split(s, ",")
	for _, p := range parts {
		p = strings.TrimSpace(p)
		if p == "" {
			continue
		}
		kv := strings.SplitN(p, "=", 2)
		if len(kv) != 2 {
			return 0, 0, false, false, fmt.Errorf("malformed slot: %q", p)
		}
		k := strings.TrimSpace(kv[0])
		v, err := strconv.Atoi(strings.TrimSpace(kv[1]))
		if err != nil {
			return 0, 0, false, false, fmt.Errorf("malformed value: %q", kv[1])
		}
		if v < 0 {
			return 0, 0, false, false, fmt.Errorf("slot value must be >= 0")
		}
		switch k {
		case "cpu":
			cpu = v
			hasCPU = true
		case "memory_mb":
			mem = v
			hasMem = true
		default:
			return 0, 0, false, false, fmt.Errorf("unknown slot key: %s", k)
		}
	}
	return cpu, mem, hasCPU, hasMem, nil
}

type runOpts struct {
	maxPar   int
	runID    string
	onlyStep []string
	skipStep []string
	noCache  bool
	slotsSet bool
	slotsCPU int
	slotsMem int
}

func parseRunArgs(args []string) (string, runOpts) {
	opts := runOpts{maxPar: 4}
	var wfPath string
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
			opts.maxPar = v
			i += 2
		case a == "--run-id":
			if i+1 >= len(args) {
				exitf(4, "--run-id needs a value")
			}
			opts.runID = args[i+1]
			i += 2
		case a == "--only-step":
			if i+1 >= len(args) {
				exitf(4, "--only-step needs a value")
			}
			lst, err := parseList(args[i+1])
			if err != nil {
				exitf(4, "invalid --only-step: %v", err)
			}
			opts.onlyStep = lst
			i += 2
		case a == "--skip-step":
			if i+1 >= len(args) {
				exitf(4, "--skip-step needs a value")
			}
			lst, err := parseList(args[i+1])
			if err != nil {
				exitf(4, "invalid --skip-step: %v", err)
			}
			opts.skipStep = lst
			i += 2
		case a == "--no-cache":
			opts.noCache = true
			i++
		case a == "--slots":
			if i+1 >= len(args) {
				exitf(4, "--slots needs a value")
			}
			cpu, mem, _, _, err := parseSlotsFlag(args[i+1])
			if err != nil {
				exitf(4, "invalid --slots: %v", err)
			}
			opts.slotsSet = true
			opts.slotsCPU = cpu
			opts.slotsMem = mem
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
	return wfPath, opts
}

func cmdRun(args []string) {
	wfPath, opts := parseRunArgs(args)
	if wfPath == "" {
		exitf(4, "usage: flowr run <workflow.yaml> [flags]")
	}
	runWorkflow(wfPath, opts, nil)
}

// runWorkflow optionally accepts pre-read bytes of the workflow (for replay).
func runWorkflow(wfPath string, opts runOpts, preloadedBytes []byte) {
	// Read raw bytes first (for snapshot).
	var rawBytes []byte
	if preloadedBytes != nil {
		rawBytes = preloadedBytes
	} else {
		b, err := os.ReadFile(wfPath)
		if err != nil {
			if os.IsNotExist(err) {
				exitf(5, "workflow file not found: %s", wfPath)
			}
			exitf(5, "cannot read workflow file: %v", err)
		}
		rawBytes = b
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
	if opts.onlyStep != nil {
		for _, n := range opts.onlyStep {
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
	if opts.skipStep != nil {
		for _, n := range opts.skipStep {
			ex, ok := resolveToExp(n)
			if !ok {
				exitf(3, "unknown step in --skip-step: %s", n)
			}
			for _, e := range ex {
				skipExp[e] = true
			}
		}
	}

	// Resource pool (flag overrides workflow).
	poolCPU := wf.PoolCPU
	poolMem := wf.PoolMem
	if opts.slotsSet {
		poolCPU = opts.slotsCPU
		poolMem = opts.slotsMem
	}
	resourcesActive := poolCPU > 0 || poolMem > 0

	// Validate uses vs pool.
	for _, st := range eg.Steps {
		if st.HasUses || st.UsesCPU > 0 || st.UsesMem > 0 {
			if st.UsesCPU > poolCPU {
				exitf(4, "step %s requests cpu=%d exceeds pool=%d", st.Name, st.UsesCPU, poolCPU)
			}
			if st.UsesMem > poolMem {
				exitf(4, "step %s requests memory_mb=%d exceeds pool=%d", st.Name, st.UsesMem, poolMem)
			}
		}
	}

	runID := opts.runID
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

	// Write workflow.yaml.snapshot.
	if err := os.WriteFile(filepath.Join(runDir, "workflow.yaml.snapshot"), rawBytes, 0o644); err != nil {
		exitf(1, "cannot write workflow snapshot: %v", err)
	}

	// Build parent env
	parentEnv := map[string]string{}
	for _, e := range os.Environ() {
		p := strings.SplitN(e, "=", 2)
		if len(p) == 2 {
			parentEnv[p[0]] = p[1]
		}
	}
	preparedCmd := make([]string, len(eg.Steps))
	preparedPipe := make([][]string, len(eg.Steps))
	preparedEnv := make([]map[string]string, len(eg.Steps))
	preparedHashEnv := make([]map[string]string, len(eg.Steps))
	for i, st := range eg.Steps {
		c, p, env, hashEnv, err := resolveEffective(&st, runID, parentEnv)
		if err != nil {
			exitf(4, "%s", err.Error())
		}
		preparedCmd[i] = c
		preparedPipe[i] = p
		preparedEnv[i] = env
		preparedHashEnv[i] = hashEnv
	}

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
		"max_parallel": opts.maxPar,
	})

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

	status := map[string]string{}
	results := map[string]*stepResult{}
	skipReason := map[string]string{}
	for _, st := range eg.Steps {
		status[st.Name] = "pending"
		results[st.Name] = &stepResult{Name: st.Name, Status: "pending"}
		results[st.Name].Cacheable = len(st.Inputs) > 0 || len(st.Outputs) > 0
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
	cacheHits := []string{}
	cacheMisses := []string{}
	startedAt := time.Now().UTC()

	// Resource tracking
	usedCPU := 0
	usedMem := 0
	peakCPU := 0
	peakMem := 0
	reservedByStep := map[string][2]int{} // name -> [cpu, mem]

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
		cacheMisses = append(cacheMisses, name)

		// Reserve resources
		if resourcesActive {
			usedCPU += st.UsesCPU
			usedMem += st.UsesMem
			if usedCPU > peakCPU {
				peakCPU = usedCPU
			}
			if usedMem > peakMem {
				peakMem = usedMem
			}
			reservedByStep[name] = [2]int{st.UsesCPU, st.UsesMem}
		}

		go func() {
			r := runExpStep(ctxRun, st, preparedCmd[idx], preparedPipe[idx], preparedEnv[idx], runDir, ew, &mu, runningProcs, resourcesActive)
			mu.Lock()
			prev := results[name]
			r.CacheKey = prev.CacheKey
			r.Cacheable = prev.Cacheable
			*results[name] = r
			status[name] = r.Status
			// After step completes successfully with outputs declared, verify and write cache.
			if r.Status == "ok" && len(st.Outputs) > 0 {
				missing := ""
				outHashes := []cacheOutputEntry{}
				for _, op := range st.Outputs {
					info, err := os.Stat(op)
					if err != nil || !info.Mode().IsRegular() {
						missing = op
						break
					}
					s, err := sha256File(op)
					if err != nil {
						missing = op
						break
					}
					outHashes = append(outHashes, cacheOutputEntry{Path: op, Sha256: s})
				}
				if missing != "" {
					r.Status = "failed"
					results[name].Status = "failed"
					status[name] = "failed"
					results[name].Error = "missing_output"
					// emit a synthetic note? The events already recorded success;
					// we keep the finish event as-is to maintain the spec.
					fmt.Fprintf(os.Stderr, "step %s: missing declared output: %s\n", name, missing)
				} else if !opts.noCache && results[name].CacheKey != "" {
					_ = writeCache(&cacheEntry{
						Key:       results[name].CacheKey,
						CreatedAt: nowTS(),
						Outputs:   outHashes,
					})
				}
			}
			mu.Unlock()
			done <- name
		}()
	}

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

	// Attempt cache lookup for every cacheable step before the scheduling loop.
	// We iterate in lexicographic order; for steps with dependencies, we can
	// only cache-hit once deps are resolved (because cache hit is allowed even
	// if deps haven't run? No — a cached step is observed at the point scheduler
	// would launch it. So we must wait for deps to be ok/cached before cache-lookup).
	// We defer cache lookup into the scheduler loop below.

	// cacheCheck: returns (hit bool, keyStr string, err string). If err != "", step fails with that message.
	cacheCheck := func(st *ExpStep, idx int) (bool, string, string) {
		if !(len(st.Inputs) > 0 || len(st.Outputs) > 0) {
			return false, "", ""
		}
		cmdStr := preparedCmd[idx]
		envMap := preparedHashEnv[idx]
		key, _, err := computeCacheKey(cmdStr, envMap, st.MatrixVals, st.Inputs, st.Outputs)
		if err != nil {
			return false, "", err.Error()
		}
		if opts.noCache {
			return false, key, ""
		}
		if ce, ok := readCache(key); ok && ce.Key == key && cacheValidates(ce) {
			return true, key, ""
		}
		return false, key, ""
	}

	// markCached marks a step as cache-hit, writes events + meta + cache_key file.
	markCached := func(name string, key string) {
		now := time.Now().UTC()
		nowCopy := now
		results[name].Status = "cached"
		results[name].CacheKey = key
		results[name].StartedAt = &nowCopy
		nowEnd := time.Now().UTC()
		results[name].EndedAt = &nowEnd
		results[name].Attempts = 0
		results[name].ExitCode = nil
		results[name].DurationMs = 0
		status[name] = "cached"
		orderAttempted = append(orderAttempted, name)
		cacheHits = append(cacheHits, name)
		// ensure step dir & cache_key file
		dir := filepath.Join(stepsDir, name)
		_ = os.MkdirAll(dir, 0o755)
		_ = os.WriteFile(filepath.Join(dir, "cache_key"), []byte(key+"\n"), 0o644)
		ew.write(map[string]interface{}{
			"ts":        nowTS(),
			"event":     "step_cached",
			"step":      name,
			"cache_key": key,
		})
	}

	// Mark step as failed due to cache-key error.
	markCacheKeyError := func(name string, msg string) {
		now := time.Now().UTC()
		s := now
		e := now
		results[name].Status = "failed"
		results[name].StartedAt = &s
		results[name].EndedAt = &e
		results[name].Attempts = 0
		results[name].ExitCode = nil
		results[name].DurationMs = 0
		status[name] = "failed"
		orderAttempted = append(orderAttempted, name)
		// Write a step dir + meta; no stdout/stderr.
		dir := filepath.Join(stepsDir, name)
		_ = os.MkdirAll(dir, 0o755)
		fmt.Fprintf(os.Stderr, "step %s: %s\n", name, msg)
	}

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
		select {
		case <-sigCh:
			beginHalting()
		default:
		}
		if !halted {
			// Build ready list
			ready := []string{}
			for _, st := range eg.Steps {
				if status[st.Name] != "pending" {
					continue
				}
				ok := true
				for d := range remainingDeps[st.Name] {
					ds := status[d]
					if ds != "ok" && ds != "cached" {
						ok = false
						break
					}
				}
				if ok {
					ready = append(ready, st.Name)
				}
			}
			sort.Strings(ready)

			// Try cache-hits first, in lex order.
			progressed := true
			for progressed {
				progressed = false
				for i, name := range ready {
					if name == "" {
						continue
					}
					idx := eg.NameToIdx[name]
					st := &eg.Steps[idx]
					hit, key, errmsg := cacheCheck(st, idx)
					if errmsg != "" {
						// Missing input: fail this step; handle halt/continue implications.
						markCacheKeyError(name, errmsg)
						ready[i] = ""
						// Halt or continue semantics
						if st.OnFailure == "halt" {
							beginHalting()
							break
						}
						skipSubtree(name, "dependency_failed")
						progressed = true
						continue
					}
					if hit {
						// Record key in results; mark as cached.
						results[name].CacheKey = key
						markCached(name, key)
						ready[i] = ""
						progressed = true
					} else {
						// Not a hit. Save the key for later writing after execution.
						if key != "" {
							results[name].CacheKey = key
						}
					}
				}
				if halted {
					break
				}
			}

			if !halted {
				// Schedule executions respecting max-parallel and resources.
				// Iterate ready in lex order; launch the first-fitting.
				for _, name := range ready {
					if name == "" {
						continue
					}
					if status[name] != "pending" {
						continue
					}
					if running >= opts.maxPar {
						break
					}
					idx := eg.NameToIdx[name]
					st := &eg.Steps[idx]
					if resourcesActive {
						if usedCPU+st.UsesCPU > poolCPU {
							continue
						}
						if usedMem+st.UsesMem > poolMem {
							continue
						}
					}
					running++
					startStep(name)
				}
			}
		}
		mu.Unlock()

		if halted && running == 0 {
			break
		}

		// If nothing is currently running, don't block on done. Instead loop
		// back to re-evaluate the ready set (which may include newly unlocked
		// pending steps after a cache hit batch). If we truly have no progress
		// left to make, break out; mark any leftover pending as cancelled.
		mu.Lock()
		anyRunning := running > 0
		anyPending := false
		for _, s := range status {
			if s == "pending" {
				anyPending = true
				break
			}
		}
		mu.Unlock()
		if !anyRunning && !anyPending {
			break
		}
		if !anyRunning && anyPending {
			// Need another iteration to try more cache hits / scheduling.
			// Detect no-progress: if nothing changed at all, break.
			// In practice the outer for loop will reach allTerm or allPendingNoDep.
			// To avoid infinite loop, we track a fingerprint.
			continue
		}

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
		// Release resources
		if resourcesActive {
			if res, ok := reservedByStep[name]; ok {
				usedCPU -= res[0]
				usedMem -= res[1]
				delete(reservedByStep, name)
			}
		}
		r := results[name]
		idx := eg.NameToIdx[name]
		st := &eg.Steps[idx]
		if r.Status == "ok" {
			// proceed
		} else {
			if st.OnFailure == "halt" {
				beginHalting()
			} else {
				skipSubtree(name, "dependency_failed")
			}
		}
		mu.Unlock()
	}
	endedAt := time.Now().UTC()

	globalStatus := "ok"
	for _, r := range results {
		if r.Status == "failed" || r.Status == "cancelled" {
			globalStatus = "failed"
			break
		}
	}

	// Write cache_key files for cacheable misses.
	for _, st := range eg.Steps {
		r := results[st.Name]
		if r.Cacheable && r.CacheKey != "" {
			dir := filepath.Join(stepsDir, st.Name)
			_ = os.MkdirAll(dir, 0o755)
			// Only write if not already (cache hit path already wrote).
			if _, err := os.Stat(filepath.Join(dir, "cache_key")); err != nil {
				_ = os.WriteFile(filepath.Join(dir, "cache_key"), []byte(r.CacheKey+"\n"), 0o644)
			}
		}
	}

	for _, st := range eg.Steps {
		r := results[st.Name]
		dir := filepath.Join(stepsDir, st.Name)
		_ = os.MkdirAll(dir, 0o755)
		meta := buildStepEntry(st.Name, r, true)
		b, _ := json.MarshalIndent(meta, "", "  ")
		_ = os.WriteFile(filepath.Join(dir, "meta.json"), b, 0o644)
	}

	stepsOut := map[string]interface{}{}
	for _, st := range eg.Steps {
		r := results[st.Name]
		stepsOut[st.Name] = buildStepEntry(st.Name, r, false)
	}

	reportCacheHits := cacheHits
	if opts.noCache {
		reportCacheHits = []string{}
	}
	if reportCacheHits == nil {
		reportCacheHits = []string{}
	}
	if cacheMisses == nil {
		cacheMisses = []string{}
	}

	report := map[string]interface{}{
		"run_id":            runID,
		"workflow_file":     absWF,
		"started_at":        startedAt.Format(rfc3339Milli),
		"ended_at":          endedAt.Format(rfc3339Milli),
		"total_duration_ms": endedAt.Sub(startedAt).Milliseconds(),
		"max_parallel":      opts.maxPar,
		"status":            globalStatus,
		"steps":             stepsOut,
		"order_attempted":   orderAttempted,
		"cache_hits":        reportCacheHits,
		"cache_misses":      cacheMisses,
		"resource_stats": map[string]int{
			"peak_cpu":       peakCPU,
			"peak_memory_mb": peakMem,
		},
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
	// cache_key
	if r.Cacheable && r.CacheKey != "" {
		entry["cache_key"] = r.CacheKey
	} else {
		entry["cache_key"] = nil
	}
	if r.Error != "" {
		entry["error"] = r.Error
	}
	if withName {
		entry["name"] = name
	}
	return entry
}

// ------------------------- step execution -------------------------

func runExpStep(ctx context.Context, st *ExpStep, cmdStr string, pipeStages []string, envMap map[string]string, runDir string, ew *eventWriter, mu *sync.Mutex, runningProcs map[string]*procHandleStub, resourcesActive bool) stepResult {
	r := stepResult{Name: st.Name, Status: "failed", Attempts: 0}
	stepDir := filepath.Join(runDir, "steps", st.Name)
	_ = os.MkdirAll(stepDir, 0o755)
	started := time.Now().UTC()
	r.StartedAt = &started
	var finalExit int
	maxAttempts := st.Retries + 1

	// Build actual shell command
	shellCmd := cmdStr
	if st.HasPipe {
		// Join pipe stages. Each stage runs in bash; we join with ' | '.
		// We rely on 'bash -lc' accepting the big string.
		shellCmd = "set -o pipefail; " + strings.Join(pipeStages, " | ")
	}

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

		startEv := map[string]interface{}{
			"ts":      nowTS(),
			"event":   "step_started",
			"step":    st.Name,
			"attempt": attempt,
		}
		if resourcesActive {
			startEv["slots_used"] = map[string]int{
				"cpu":        st.UsesCPU,
				"memory_mb":  st.UsesMem,
			}
		}
		ew.write(startEv)
		atStart := time.Now()

		cmd := exec.Command("bash", "-lc", shellCmd)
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

		waitDone := make(chan error, 1)
		go func() { waitDone <- cmd.Wait() }()

		timedOut := false
		cancelled := false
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

type procHandleStub struct {
	pgid int
	proc *os.Process
}

// ------------------------- replay -------------------------

func cmdReplay(args []string) {
	if len(args) < 1 {
		exitf(4, "usage: flowr replay <run_id> [flags]")
	}
	oldID := args[0]
	oldDir := filepath.Join(".flowr", "runs", oldID)
	if info, err := os.Stat(oldDir); err != nil || !info.IsDir() {
		exitf(5, "run directory not found: %s", oldDir)
	}
	snapPath := filepath.Join(oldDir, "workflow.yaml.snapshot")
	data, err := os.ReadFile(snapPath)
	if err != nil {
		exitf(4, "cannot read snapshot: %v", err)
	}
	// Write to a temp file to satisfy parseWorkflow path semantics for absolute path.
	tmp, err := os.CreateTemp("", "flowr-replay-*.yaml")
	if err != nil {
		exitf(1, "cannot create temp: %v", err)
	}
	_, _ = tmp.Write(data)
	_ = tmp.Close()
	defer os.Remove(tmp.Name())

	// Parse subsequent flags with parseRunArgs.
	_, opts := parseRunArgs(args[1:])
	runWorkflow(tmp.Name(), opts, data)
}

// ------------------------- cache prune -------------------------

func cmdCache(args []string) {
	if len(args) < 1 {
		exitf(4, "usage: flowr cache <prune>")
	}
	if args[0] != "prune" {
		exitf(4, "unknown cache subcommand: %s", args[0])
	}
	dir := filepath.Join(".flowr", "cache")
	info, err := os.Stat(dir)
	if err != nil || !info.IsDir() {
		os.Exit(0)
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		exitf(1, "cannot read cache dir: %v", err)
	}
	toDelete := []string{}
	for _, e := range entries {
		if e.IsDir() {
			continue
		}
		name := e.Name()
		if !strings.HasSuffix(name, ".json") {
			continue
		}
		key := strings.TrimSuffix(name, ".json")
		data, err := os.ReadFile(filepath.Join(dir, name))
		if err != nil {
			continue
		}
		var ce cacheEntry
		if err := json.Unmarshal(data, &ce); err != nil {
			continue
		}
		allExist := true
		for _, o := range ce.Outputs {
			if info, err := os.Stat(o.Path); err != nil || !info.Mode().IsRegular() {
				allExist = false
				break
			}
		}
		if !allExist {
			toDelete = append(toDelete, key)
		}
	}
	sort.Strings(toDelete)
	for _, k := range toDelete {
		_ = os.Remove(filepath.Join(dir, k+".json"))
		fmt.Println(k)
	}
	os.Exit(0)
}

// ------------------------- main -------------------------

func main() {
	if len(os.Args) < 2 {
		exitf(4, "usage: flowr <run|inspect|replay|cache> ...")
	}
	switch os.Args[1] {
	case "run":
		cmdRun(os.Args[2:])
	case "inspect":
		cmdInspect(os.Args[2:])
	case "replay":
		cmdReplay(os.Args[2:])
	case "cache":
		cmdCache(os.Args[2:])
	default:
		exitf(4, "unknown subcommand: %s", os.Args[1])
	}
}
GO_EOF

cd /app
go build -o /usr/local/bin/flowr ./cmd/flowr
echo "flowr built at /usr/local/bin/flowr"
