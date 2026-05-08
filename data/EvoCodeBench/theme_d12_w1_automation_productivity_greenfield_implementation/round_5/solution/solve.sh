#!/usr/bin/env bash
set -euo pipefail

cd /app

mkdir -p cmd/flowr

cat > cmd/flowr/main.go <<'GO_EOF'
package main

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	mathrand "math/rand"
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
	"version": {}, "env": {}, "steps": {}, "resources": {}, "hooks": {},
	"secrets": {},
}
var allowedStepKeys = map[string]struct{}{
	"name": {}, "cmd": {}, "pipe": {}, "needs": {}, "env": {},
	"retries": {}, "timeout_ms": {}, "on_failure": {},
	"matrix": {}, "inputs": {}, "outputs": {}, "uses": {},
	"retry": {}, "when": {}, "foreach": {}, "artifacts": {},
}
var allowedForeachKeys = map[string]struct{}{
	"items": {},
}
var allowedSecretsKeys = map[string]struct{}{"keys": {}}
var allowedArtifactKeys = map[string]struct{}{
	"name": {}, "path": {}, "required": {},
}
var artifactNameRe = regexp.MustCompile(`^[A-Za-z0-9_][A-Za-z0-9_.-]*$`)
var stepOutRefRe = regexp.MustCompile(`\$\{step\.([A-Za-z0-9_][A-Za-z0-9_.-]*)\.output\.([A-Za-z_][A-Za-z0-9_]*)\}`)
var stepOutItemsRe = regexp.MustCompile(`^step\.([A-Za-z0-9_][A-Za-z0-9_.-]*)\.output\.([A-Za-z_][A-Za-z0-9_]*)$`)
var allowedResourceKeys = map[string]struct{}{
	"cpu": {}, "memory_mb": {},
}
var allowedHookKeys = map[string]struct{}{
	"on_start": {}, "on_success": {}, "on_failure": {},
}
var allowedRetryKeys = map[string]struct{}{
	"count": {}, "backoff": {}, "initial_ms": {}, "max_ms": {}, "jitter": {},
}

func hasGlobMeta(s string) bool {
	return strings.ContainsAny(s, "*?[")
}

// ------------------------- errors/exits -------------------------

func exitf(code int, format string, a ...interface{}) {
	stderrf(format+"\n", a...)
	os.Exit(code)
}

func stderrf(format string, a ...interface{}) {
	msg := fmt.Sprintf(format, a...)
	if globalSinkRedactor != nil {
		msg = globalSinkRedactor.redact(msg)
	}
	_, _ = io.WriteString(os.Stderr, msg)
}

// ------------------------- source step -------------------------

type MatrixAxis struct {
	Name   string
	Values []string
}

type RetryPolicy struct {
	Count     int
	Backoff   string // fixed|linear|exponential
	InitialMs int
	MaxMs     int
	Jitter    bool
}

type ArtifactDecl struct {
	Name     string
	Path     string
	Required bool
}

type ForeachSpec struct {
	// Kind: "env" (single ${VAR}), "literal" (YAML list), "stepref" (step.NAME.output.KEY)
	Kind       string
	EnvVar     string   // for Kind="env" (the VAR name)
	RawEnv     string   // raw "${VAR}" string for error reporting
	LitItems   []string // for Kind="literal"
	RefStep    string   // for Kind="stepref" (producer name)
	RefKey     string   // for Kind="stepref"
}

type SrcStep struct {
	Name         string
	Cmd          string   // empty if Pipe is set
	Pipe         []string // empty if Cmd is set
	HasPipe      bool
	Needs        []string
	Env          map[string]string
	EnvKeys      []string
	Retries      int
	HasRetries   bool
	HasRetryBlk  bool
	Retry        RetryPolicy
	TimeoutMs    int
	OnFailure    string
	Matrix       []MatrixAxis
	Inputs       []string
	Outputs      []string
	UsesCPU      int
	UsesMem      int
	HasUses      bool
	SrcIndex     int
	When         string
	HasWhen      bool
	HasForeach   bool
	Foreach      ForeachSpec
	Artifacts    []ArtifactDecl
}

type HookConfig struct {
	OnStartCmd   string
	HasOnStart   bool
	OnSuccessCmd string
	HasOnSuccess bool
	OnFailureCmd string
	HasOnFailure bool
}

type Workflow struct {
	Version    int
	Env        map[string]string
	Steps      []SrcStep
	PoolCPU    int
	PoolMem    int
	HasPool    bool
	Hooks      HookConfig
	SecretKeys []string // declared secret key names (order preserved from YAML)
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
		if k == "timeout_ms" {
			exitf(4, "timeout_ms is only permitted on steps")
		}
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

	if n := findChild(doc, "hooks"); n != nil {
		if n.Kind != yaml.MappingNode {
			exitf(4, "hooks must be a mapping")
		}
		for i := 0; i < len(n.Content); i += 2 {
			k := n.Content[i].Value
			if _, ok := allowedHookKeys[k]; !ok {
				exitf(4, "unknown hook key: %s", k)
			}
			v, ok := scalarToString(n.Content[i+1])
			if !ok {
				exitf(4, "hooks.%s must be string", k)
			}
			if v == "" {
				exitf(4, "hooks.%s must be non-empty", k)
			}
			if strings.Contains(v, "\x00") {
				exitf(4, "hooks.%s contains NUL byte", k)
			}
			switch k {
			case "on_start":
				wf.Hooks.OnStartCmd = v
				wf.Hooks.HasOnStart = true
			case "on_success":
				wf.Hooks.OnSuccessCmd = v
				wf.Hooks.HasOnSuccess = true
			case "on_failure":
				wf.Hooks.OnFailureCmd = v
				wf.Hooks.HasOnFailure = true
			}
		}
	}

	if n := findChild(doc, "secrets"); n != nil {
		if n.Kind != yaml.MappingNode {
			exitf(4, "secrets must be a mapping")
		}
		for i := 0; i < len(n.Content); i += 2 {
			k := n.Content[i].Value
			if _, ok := allowedSecretsKeys[k]; !ok {
				exitf(4, "unknown secrets key: %s", k)
			}
			if k == "keys" {
				kn := n.Content[i+1]
				if kn.Kind != yaml.SequenceNode {
					exitf(4, "secrets.keys must be a list")
				}
				seenSec := map[string]bool{}
				for _, c := range kn.Content {
					v, ok := scalarToString(c)
					if !ok {
						exitf(4, "secrets.keys entries must be strings")
					}
					if v == "" {
						exitf(4, "secrets.keys entry must be non-empty")
					}
					if !identRe.MatchString(v) {
						exitf(4, "invalid secret key name: %q", v)
					}
					if seenSec[v] {
						exitf(4, "duplicate secret key: %s", v)
					}
					seenSec[v] = true
					wf.SecretKeys = append(wf.SecretKeys, v)
				}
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
			st.HasRetries = true
		}

		if nn := findChild(sn, "retry"); nn != nil {
			if st.HasRetries {
				exitf(4, "step %s: retry and retries are mutually exclusive", st.Name)
			}
			if nn.Kind != yaml.MappingNode {
				exitf(4, "step %s: retry must be a mapping", st.Name)
			}
			st.HasRetryBlk = true
			// Defaults
			st.Retry.Backoff = "fixed"
			st.Retry.InitialMs = 100
			st.Retry.MaxMs = 0
			st.Retry.Jitter = false
			hasCount := false
			for j := 0; j < len(nn.Content); j += 2 {
				k := nn.Content[j].Value
				if _, ok := allowedRetryKeys[k]; !ok {
					exitf(4, "step %s: unknown retry key: %s", st.Name, k)
				}
				vn := nn.Content[j+1]
				switch k {
				case "count":
					var v int
					if err := vn.Decode(&v); err != nil {
						exitf(4, "step %s: retry.count must be integer", st.Name)
					}
					if v < 0 {
						exitf(4, "step %s: retry.count must be >= 0", st.Name)
					}
					st.Retry.Count = v
					hasCount = true
				case "initial_ms":
					var v int
					if err := vn.Decode(&v); err != nil {
						exitf(4, "step %s: retry.initial_ms must be integer", st.Name)
					}
					if v < 0 {
						exitf(4, "step %s: retry.initial_ms must be >= 0", st.Name)
					}
					st.Retry.InitialMs = v
				case "max_ms":
					var v int
					if err := vn.Decode(&v); err != nil {
						exitf(4, "step %s: retry.max_ms must be integer", st.Name)
					}
					if v < 0 {
						exitf(4, "step %s: retry.max_ms must be >= 0", st.Name)
					}
					st.Retry.MaxMs = v
				case "backoff":
					v, ok := scalarToString(vn)
					if !ok {
						exitf(4, "step %s: retry.backoff must be string", st.Name)
					}
					if v != "fixed" && v != "linear" && v != "exponential" {
						exitf(4, "step %s: retry.backoff must be fixed|linear|exponential", st.Name)
					}
					st.Retry.Backoff = v
				case "jitter":
					if vn.Kind != yaml.ScalarNode {
						exitf(4, "step %s: retry.jitter must be boolean", st.Name)
					}
					lv := strings.ToLower(vn.Value)
					if lv != "true" && lv != "false" {
						exitf(4, "step %s: retry.jitter must be boolean", st.Name)
					}
					st.Retry.Jitter = lv == "true"
				}
			}
			if !hasCount {
				exitf(4, "step %s: retry.count is required", st.Name)
			}
			st.Retries = st.Retry.Count
		}

		if nn := findChild(sn, "when"); nn != nil {
			v, ok := scalarToString(nn)
			if !ok {
				exitf(4, "step %s: when must be a string", st.Name)
			}
			if strings.Contains(v, "\x00") {
				exitf(4, "step %s: when contains NUL byte", st.Name)
			}
			st.When = v
			st.HasWhen = true
		}

		if nn := findChild(sn, "timeout_ms"); nn != nil {
			raw := nn.Value
			var v int
			if err := nn.Decode(&v); err != nil {
				exitf(4, "invalid timeout_ms: %s", raw)
			}
			if v < 0 {
				exitf(4, "invalid timeout_ms: %d", v)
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
			if st.HasForeach {
				exitf(4, "step %s: foreach and matrix are mutually exclusive", st.Name)
			}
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

		if nn := findChild(sn, "foreach"); nn != nil {
			if len(st.Matrix) > 0 {
				exitf(4, "step %s: foreach and matrix are mutually exclusive", st.Name)
			}
			if nn.Kind != yaml.MappingNode {
				exitf(4, "step %s: foreach must be a mapping", st.Name)
			}
			st.HasForeach = true
			hasItems := false
			for j := 0; j < len(nn.Content); j += 2 {
				k := nn.Content[j].Value
				if _, ok := allowedForeachKeys[k]; !ok {
					exitf(4, "step %s: unknown foreach key: %s", st.Name, k)
				}
				if k == "items" {
					hasItems = true
					itN := nn.Content[j+1]
					if itN.Kind == yaml.ScalarNode {
						v := itN.Value
						if v == "" {
							exitf(4, "step %s: foreach.items must be non-empty", st.Name)
						}
						// Check if it matches step.NAME.output.KEY
						if m := stepOutItemsRe.FindStringSubmatch(v); m != nil {
							st.Foreach.Kind = "stepref"
							st.Foreach.RefStep = m[1]
							st.Foreach.RefKey = m[2]
						} else {
							// must be ${VAR}
							if !(len(v) >= 3 && v[0] == '$' && v[1] == '{' && v[len(v)-1] == '}') {
								exitf(4, "step %s: foreach.items scalar must be ${VAR} or step.NAME.output.KEY", st.Name)
							}
							inner := v[2 : len(v)-1]
							if !identRe.MatchString(inner) {
								exitf(4, "step %s: foreach.items invalid variable: %q", st.Name, inner)
							}
							st.Foreach.Kind = "env"
							st.Foreach.EnvVar = inner
							st.Foreach.RawEnv = v
						}
					} else if itN.Kind == yaml.SequenceNode {
						if len(itN.Content) == 0 {
							exitf(4, "step %s: foreach.items list must be non-empty", st.Name)
						}
						st.Foreach.Kind = "literal"
						for _, c := range itN.Content {
							s, ok := scalarToString(c)
							if !ok {
								exitf(4, "step %s: foreach.items entries must be scalars", st.Name)
							}
							if s == "" {
								exitf(4, "step %s: foreach.items entry must be non-empty", st.Name)
							}
							if strings.Contains(s, "\x00") {
								exitf(4, "step %s: foreach.items entry contains NUL", st.Name)
							}
							st.Foreach.LitItems = append(st.Foreach.LitItems, s)
						}
					} else {
						exitf(4, "step %s: foreach.items must be scalar or list", st.Name)
					}
				}
			}
			if !hasItems {
				exitf(4, "step %s: foreach.items is required", st.Name)
			}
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
				if hasGlobMeta(v) {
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

		if nn := findChild(sn, "artifacts"); nn != nil {
			if nn.Kind != yaml.SequenceNode {
				exitf(4, "step %s: artifacts must be a list", st.Name)
			}
			seenArt := map[string]bool{}
			for ai, am := range nn.Content {
				if am.Kind != yaml.MappingNode {
					exitf(4, "step %s: artifacts[%d] must be a mapping", st.Name, ai)
				}
				for _, k := range mapKeys(am) {
					if _, ok := allowedArtifactKeys[k]; !ok {
						exitf(4, "step %s: artifacts[%d] unknown key %q", st.Name, ai, k)
					}
				}
				decl := ArtifactDecl{}
				nameN := findChild(am, "name")
				pathN := findChild(am, "path")
				reqN := findChild(am, "required")
				if nameN == nil {
					exitf(4, "step %s: artifacts[%d] missing name", st.Name, ai)
				}
				if pathN == nil {
					exitf(4, "step %s: artifacts[%d] missing path", st.Name, ai)
				}
				if reqN == nil {
					exitf(4, "step %s: artifacts[%d] missing required", st.Name, ai)
				}
				nv, ok := scalarToString(nameN)
				if !ok || nv == "" {
					exitf(4, "step %s: artifacts[%d] name must be a non-empty string", st.Name, ai)
				}
				if !artifactNameRe.MatchString(nv) {
					exitf(4, "step %s: artifacts[%d] invalid name %q", st.Name, ai, nv)
				}
				if seenArt[nv] {
					exitf(4, "step %s: artifacts[%d] duplicate name %q", st.Name, ai, nv)
				}
				seenArt[nv] = true
				decl.Name = nv
				pv, ok := scalarToString(pathN)
				if !ok {
					exitf(4, "step %s: artifacts[%d] path must be a string", st.Name, ai)
				}
				if pv == "" {
					exitf(4, "step %s: artifacts[%d] path must be non-empty", st.Name, ai)
				}
				if strings.Contains(pv, "\x00") {
					exitf(4, "step %s: artifacts[%d] path contains NUL", st.Name, ai)
				}
				if strings.HasPrefix(pv, "/") {
					exitf(4, "step %s: artifacts[%d] path must be relative", st.Name, ai)
				}
				// C2: strip leading ./ then validate segments.
				normPath := pv
				for strings.HasPrefix(normPath, "./") {
					normPath = strings.TrimPrefix(normPath, "./")
				}
				if normPath == "" {
					exitf(4, "invalid artifact path: %s", pv)
				}
				if strings.HasSuffix(normPath, "/") {
					exitf(4, "invalid artifact path: %s", pv)
				}
				segs := strings.Split(normPath, "/")
				for _, seg := range segs {
					if seg == "" {
						exitf(4, "invalid artifact path: %s", pv)
					}
					if seg == ".." {
						exitf(4, "invalid artifact path: %s", pv)
					}
				}
				decl.Path = normPath
				if reqN.Kind != yaml.ScalarNode {
					exitf(4, "step %s: artifacts[%d] required must be boolean", st.Name, ai)
				}
				lv := strings.ToLower(reqN.Value)
				if lv != "true" && lv != "false" {
					exitf(4, "step %s: artifacts[%d] required must be boolean", st.Name, ai)
				}
				decl.Required = lv == "true"
				st.Artifacts = append(st.Artifacts, decl)
			}
		}

		wf.Steps = append(wf.Steps, st)
	}
	return wf
}

// validateStepOutputRefs scans all cmd/pipe/env/when/foreach-items strings and
// verifies every ${step.NAME.output.KEY} reference AND every foreach step-ref
// conforms to F16/F15 rules. Called before expand.
func validateStepOutputRefs(wf *Workflow) {
	// Build name->index of source steps and useful maps.
	nameIdx := map[string]int{}
	for i, st := range wf.Steps {
		nameIdx[st.Name] = i
	}
	isMatrix := func(name string) bool {
		i, ok := nameIdx[name]
		return ok && len(wf.Steps[i].Matrix) > 0
	}
	isForeach := func(name string) bool {
		i, ok := nameIdx[name]
		return ok && wf.Steps[i].HasForeach
	}
	sameAxes := func(consumerName, producerName string) bool {
		ci, ok1 := nameIdx[consumerName]
		pi, ok2 := nameIdx[producerName]
		if !ok1 || !ok2 {
			return false
		}
		ca := wf.Steps[ci].Matrix
		pa := wf.Steps[pi].Matrix
		if len(ca) != len(pa) {
			return false
		}
		for i := range ca {
			if ca[i].Name != pa[i].Name {
				return false
			}
			if len(ca[i].Values) != len(pa[i].Values) {
				return false
			}
			// Axes are pre-sorted by name. Values order matters? For our purposes,
			// require same set of values irrespective of order.
			va := append([]string(nil), ca[i].Values...)
			vb := append([]string(nil), pa[i].Values...)
			sort.Strings(va)
			sort.Strings(vb)
			for j := range va {
				if va[j] != vb[j] {
					return false
				}
			}
		}
		return true
	}
	needsClosure := func(stName string) map[string]bool {
		out := map[string]bool{}
		q := []string{stName}
		for len(q) > 0 {
			n := q[0]
			q = q[1:]
			idx, ok := nameIdx[n]
			if !ok {
				continue
			}
			for _, d := range wf.Steps[idx].Needs {
				if out[d] {
					continue
				}
				out[d] = true
				q = append(q, d)
			}
		}
		return out
	}

	// scan and validate a single string for ${step.X.output.Y}.
	checkStr := func(consumerName, s string) {
		matches := stepOutRefRe.FindAllStringSubmatch(s, -1)
		if len(matches) == 0 {
			// quick reject of partial bad refs like ${step.X.output} or ${step.X.output.123}
			if strings.Contains(s, "${step.") {
				// find all naive tokens
				idx := 0
				for idx < len(s) {
					p := strings.Index(s[idx:], "${step.")
					if p < 0 {
						break
					}
					start := idx + p
					end := strings.Index(s[start:], "}")
					if end < 0 {
						break
					}
					token := s[start : start+end+1]
					if stepOutRefRe.FindString(token) == "" {
						// Try parse for key name
						body := token[2 : len(token)-1] // strip ${ }
						// body should start with "step."
						rest := body[len("step."):]
						// split name.output.key
						p1 := strings.Index(rest, ".output.")
						if p1 < 0 {
							exitf(4, "step %s: invalid step output ref: %s", consumerName, token)
						}
						keyPart := rest[p1+len(".output."):]
						if !identRe.MatchString(keyPart) {
							exitf(4, "step %s: invalid step output key: %s", consumerName, keyPart)
						}
						exitf(4, "step %s: invalid step output ref: %s", consumerName, token)
					}
					idx = start + end + 1
				}
			}
			return
		}
		for _, m := range matches {
			base := m[1]
			key := m[2]
			if !identRe.MatchString(key) {
				exitf(4, "step %s: invalid step output key: %s", consumerName, key)
			}
			if _, ok := nameIdx[base]; !ok {
				exitf(4, "step %s: unknown step reference: %s", consumerName, base)
			}
			nc := needsClosure(consumerName)
			if !nc[base] {
				exitf(4, "step %s: step output reference requires needs: %s", consumerName, base)
			}
			if isForeach(base) {
				exitf(4, "step %s: step output reference to foreach step %s without cell suffix", consumerName, base)
			}
			if isMatrix(base) {
				// Consumer must have matching matrix axes.
				if !sameAxes(consumerName, base) {
					exitf(4, "step %s: step output reference to matrix step %s requires matching matrix axes", consumerName, base)
				}
			}
		}
	}

	for _, st := range wf.Steps {
		if st.Cmd != "" {
			checkStr(st.Name, st.Cmd)
		}
		for _, p := range st.Pipe {
			checkStr(st.Name, p)
		}
		for _, k := range st.EnvKeys {
			checkStr(st.Name, st.Env[k])
		}
		if st.HasWhen {
			checkStr(st.Name, st.When)
		}
		if st.HasForeach && st.Foreach.Kind == "stepref" {
			base := st.Foreach.RefStep
			if _, ok := nameIdx[base]; !ok {
				exitf(4, "step %s: unknown step reference in foreach.items: %s", st.Name, base)
			}
			if isForeach(base) {
				exitf(4, "step %s: foreach.items cannot reference foreach step %s", st.Name, base)
			}
			if isMatrix(base) {
				exitf(4, "step %s: foreach.items cannot reference matrix step %s", st.Name, base)
			}
			nc := needsClosure(st.Name)
			if !nc[base] {
				exitf(4, "step %s: foreach.items requires needs: %s", st.Name, base)
			}
		}
	}
}

// ------------------------- matrix expansion -------------------------

type ExpStep struct {
	Name        string
	BaseName    string // Source step base name
	Cmd         string
	Pipe        []string
	HasPipe     bool
	Needs       []string
	StepEnv     map[string]string
	StepEnvOrd  []string
	WFEnv       map[string]string
	Retries     int
	HasRetryBlk bool
	Retry       RetryPolicy
	TimeoutMs   int
	OnFailure   string
	MatrixVals  map[string]string
	Inputs      []string
	Outputs     []string
	UsesCPU     int
	UsesMem     int
	HasUses     bool
	SrcIndex    int
	When        string
	HasWhen     bool
	// Foreach runtime fields (only set on foreach-expanded cells):
	IsForeachCell bool
	ForeachIdx    int
	ForeachItem   string
	// Marks this ExpStep as the placeholder representing an unexpanded foreach base (before items resolved).
	IsForeachBase bool
	// BaseHasMatrix indicates whether the source step has a matrix (so we can resolve step.NAME.output.KEY in matrix context).
	BaseHasMatrix bool
	Artifacts     []ArtifactDecl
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
		if st.HasForeach {
			// Placeholder entry for the foreach base — cells are resolved at runtime.
			stEnvCopy := map[string]string{}
			for k, v := range st.Env {
				stEnvCopy[k] = v
			}
			envOrd := append([]string(nil), st.EnvKeys...)
			es := ExpStep{
				Name:        st.Name,
				BaseName:    st.Name,
				Cmd:         st.Cmd,
				Pipe:        append([]string(nil), st.Pipe...),
				HasPipe:     st.HasPipe,
				StepEnv:     stEnvCopy,
				StepEnvOrd:  envOrd,
				WFEnv:       wf.Env,
				Retries:     st.Retries,
				HasRetryBlk: st.HasRetryBlk,
				Retry:       st.Retry,
				TimeoutMs:   st.TimeoutMs,
				OnFailure:   st.OnFailure,
				MatrixVals:  map[string]string{},
				Inputs:      append([]string(nil), st.Inputs...),
				Outputs:     append([]string(nil), st.Outputs...),
				UsesCPU:     st.UsesCPU,
				UsesMem:     st.UsesMem,
				HasUses:     st.HasUses,
				SrcIndex:    st.SrcIndex,
				When:        st.When,
				HasWhen:     st.HasWhen,
				IsForeachBase: true,
				Artifacts:   append([]ArtifactDecl(nil), st.Artifacts...),
			}
			eg.Steps = append(eg.Steps, es)
			eg.NameToIdx[st.Name] = len(eg.Steps) - 1
			eg.IsBase[st.Name] = true
			eg.BaseToExp[st.Name] = []string{st.Name}
			continue
		}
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
				Name:        nm,
				BaseName:    st.Name,
				Cmd:         st.Cmd,
				Pipe:        append([]string(nil), st.Pipe...),
				HasPipe:     st.HasPipe,
				StepEnv:     stEnvCopy,
				StepEnvOrd:  envOrd,
				WFEnv:       wf.Env,
				Retries:     st.Retries,
				HasRetryBlk: st.HasRetryBlk,
				Retry:       st.Retry,
				TimeoutMs:   st.TimeoutMs,
				OnFailure:   st.OnFailure,
				MatrixVals:  mvals,
				Inputs:      append([]string(nil), st.Inputs...),
				Outputs:     append([]string(nil), st.Outputs...),
				UsesCPU:     st.UsesCPU,
				UsesMem:     st.UsesMem,
				HasUses:     st.HasUses,
				SrcIndex:    st.SrcIndex,
				When:        st.When,
				HasWhen:     st.HasWhen,
				BaseHasMatrix: len(st.Matrix) > 0,
				Artifacts:   append([]ArtifactDecl(nil), st.Artifacts...),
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

// secretResolverT holds declared secret names and their values (from parent env).
// Global pointer is set from cmdRun/runWorkflow after parseWorkflow runs. When
// nil, any ${secret.NAME} reference is rejected as an undefined secret.
type secretResolverT struct {
	known  map[string]bool   // declared keys
	values map[string]string // declared key -> raw value from parent env
}

var globalSecretResolver *secretResolverT
var globalSinkRedactor *redactor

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
				// Defer ${step.NAME.output.KEY} references to second-pass.
				if strings.HasPrefix(name, "step.") {
					b.WriteString("${")
					b.WriteString(name)
					b.WriteByte('}')
					i = j + 1
					continue
				}
				// Secret namespace: ${secret.NAME}
				if strings.HasPrefix(name, "secret.") {
					sname := name[len("secret."):]
					if !identRe.MatchString(sname) {
						return "", fmt.Errorf("invalid secret reference: %q", name)
					}
					if globalSecretResolver == nil || !globalSecretResolver.known[sname] {
						return "", fmt.Errorf("undefined secret: %s", sname)
					}
					if v, ok := globalSecretResolver.values[sname]; ok {
						b.WriteString(v)
					} else if v, ok := os.LookupEnv(sname); ok {
						globalSecretResolver.values[sname] = v
						b.WriteString(v)
					} else {
						globalSecretResolver.values[sname] = ""
					}
					i = j + 1
					continue
				}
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

// secondPassInterpolate resolves ${step.NAME.output.KEY} references against the
// per-run outputs map. baseName is the consumer's base name; matrixVals are the
// consumer's matrix coordinates (possibly empty). stepOutputs maps expanded
// producer names to their parsed JSON object. stepBaseHasMatrix maps base names
// to whether they're matrix-expanded. axisEq(producerBase, consumerBase) returns
// true if the producer and consumer share identical matrix axes (when consumer
// is a matrix cell and producer is a matrix base).
//
// Returns the resolved string or an error describing the missing ref.
type outputsSpec struct {
	// base name -> sorted matrix axes (or nil if not matrix)
	baseAxes map[string][]string
	// base name -> true if base is a foreach base
	isForeach map[string]bool
	// outputs: expanded name -> map[string]interface{}
	outputs map[string]map[string]interface{}
}

func secondPassInterpolate(s string, consumerMatrix map[string]string, spec *outputsSpec) (string, error) {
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
				inner := s[i+2 : j]
				if !strings.HasPrefix(inner, "step.") {
					// pass through any other ${...} unchanged (shouldn't occur — first pass resolved them)
					b.WriteString("${")
					b.WriteString(inner)
					b.WriteByte('}')
					i = j + 1
					continue
				}
				// Already validated at parse time: ${step.NAME.output.KEY}
				m := stepOutRefRe.FindStringSubmatch("${" + inner + "}")
				if m == nil {
					return "", fmt.Errorf("invalid step output ref: %s", inner)
				}
				base := m[1]
				key := m[2]
				// Producer expanded name:
				producerExp := base
				if axes, ok := spec.baseAxes[base]; ok && len(axes) > 0 {
					// Need consumer's matrix coords matching producer's axes.
					vals := map[string]string{}
					for _, ax := range axes {
						v, present := consumerMatrix[ax]
						if !present {
							return "", fmt.Errorf("missing_step_output")
						}
						vals[ax] = v
					}
					producerExp = cellName(base, vals)
				}
				outMap, ok := spec.outputs[producerExp]
				if !ok {
					return "", fmt.Errorf("missing_step_output")
				}
				v, ok := outMap[key]
				if !ok {
					return "", fmt.Errorf("missing_step_output")
				}
				b.WriteString(jsonValueToString(v))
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

func jsonValueToString(v interface{}) string {
	switch x := v.(type) {
	case string:
		return x
	case bool:
		if x {
			return "true"
		}
		return "false"
	case float64:
		// integer-valued floats -> without decimal
		if x == float64(int64(x)) {
			return strconv.FormatInt(int64(x), 10)
		}
		return strconv.FormatFloat(x, 'g', -1, 64)
	case []interface{}:
		parts := []string{}
		for _, e := range x {
			parts = append(parts, jsonValueToString(e))
		}
		return strings.Join(parts, ",")
	default:
		b, _ := json.Marshal(v)
		return string(b)
	}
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
	if st.IsForeachCell {
		builtins["FLOWR_FOREACH_IDX"] = strconv.Itoa(st.ForeachIdx)
		builtins["FLOWR_FOREACH_ITEM"] = st.ForeachItem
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
				paramsResolver,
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
				paramsResolver,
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
			paramsResolver,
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
	cacheOut := map[string]string{}
	for k, v := range parentEnv {
		out[k] = v
	}
	wfKeys := make([]string, 0, len(st.WFEnv))
	for k := range st.WFEnv {
		wfKeys = append(wfKeys, k)
	}
	sort.Strings(wfKeys)
	for _, k := range wfKeys {
		v, e := interpolate(st.WFEnv[k], []func(string) (string, bool){
			func(n string) (string, bool) { v, ok := out[n]; return v, ok },
			paramsResolver,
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
			if path, ok := findCyclePath(start, start, inScc, needs, map[string]bool{start: true}, []string{start}); ok {
				a.cycles = append(a.cycles, path)
			}
		}
		sort.Slice(a.cycles, func(i, j int) bool {
			return a.cycles[i][0] < a.cycles[j][0]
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
	validateStepOutputRefs(wf)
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
			rel := path
			if !info.Mode().IsRegular() {
				return nil
			}
			if re.MatchString(rel) {
				matches = append(matches, rel)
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
		info, err := os.Stat(pattern)
		if err != nil {
			return nil, true, nil // literal missing
		}
		if !info.Mode().IsRegular() {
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
// redactCacheValues replaces every declared secret raw value with "***" in a
// single string — used by cache-key computation so keys don't depend on the
// current secret value. Uses the global resolver plus a longest-first pass.
func redactCacheValues(s string) string {
	if globalSecretResolver == nil {
		return s
	}
	vals := []string{}
	for k := range globalSecretResolver.known {
		if v := globalSecretResolver.values[k]; v != "" {
			vals = append(vals, v)
		}
	}
	sort.Slice(vals, func(i, j int) bool { return len(vals[i]) > len(vals[j]) })
	out := s
	for _, v := range vals {
		out = strings.ReplaceAll(out, v, "***")
	}
	return out
}

func computeCacheKey(cmdStr string, env map[string]string, matrix map[string]string, inputs, outputs []string) (string, []string, error) {
	// Cache-key redacts secret values in cmd and env so the hash is stable
	// across secret rotations (F18 spec).
	cmdStr = redactCacheValues(cmdStr)
	redEnv := map[string]string{}
	for k, v := range env {
		redEnv[k] = redactCacheValues(v)
	}
	env = redEnv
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
	// env sorted — filter out run-id-specific builtins and host-volatile parent env
	// entries so cache keys are stable across runs.
	volatileEnv := map[string]bool{
		"FLOWR_RUN_ID": true,
		"_":            true,
		"SHLVL":        true,
		"OLDPWD":       true,
		"PWD":          true,
		"PS1":          true,
		"PS2":          true,
		"PS4":          true,
		"SSH_CLIENT":   true,
		"SSH_CONNECTION": true,
		"SSH_TTY":      true,
		"TERM_SESSION_ID": true,
	}
	ekeys := make([]string, 0, len(env))
	for k := range env {
		if volatileEnv[k] {
			continue
		}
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

type artifactReport struct {
	Name     string
	Path     string
	Required bool
	Present  bool
	Size     int64
	Sha256   string
}

type stepResult struct {
	Name          string
	Status        string
	Attempts      int
	ExitCode      *int
	DurationMs    int64
	StartedAt     *time.Time
	EndedAt       *time.Time
	CacheKey      string
	Cacheable     bool
	Error         string // e.g. "missing_output" or "missing_artifact" or "timeout"
	RetryAttempts []int  // actual delays slept between attempts
	WhenExpr      string // post-interpolation `when` string (for event)
	OriginalStatus string // F17: set only when Status == "inherited"
	IsForeachCell bool
	ForeachIdx    int
	ForeachItem   string
	BaseName      string
	Artifacts     []artifactReport
	TimedOut      bool // F21: true iff last attempt was reaped by timeout path
}

// ---------------- Secret redactor ----------------

type redactor struct {
	mu     sync.Mutex
	values []string // sorted longest-first
	count  int64
}

func newRedactor(vals []string) *redactor {
	filtered := []string{}
	seen := map[string]bool{}
	for _, v := range vals {
		if v == "" {
			continue
		}
		if seen[v] {
			continue
		}
		seen[v] = true
		filtered = append(filtered, v)
	}
	sort.Slice(filtered, func(i, j int) bool { return len(filtered[i]) > len(filtered[j]) })
	return &redactor{values: filtered}
}

// redact replaces each secret value in s with "***".
func (r *redactor) redact(s string) string {
	if r == nil || len(r.values) == 0 {
		return s
	}
	r.mu.Lock()
	defer r.mu.Unlock()
	out := s
	for _, v := range r.values {
		if v == "" {
			continue
		}
		cnt := strings.Count(out, v)
		if cnt > 0 {
			out = strings.ReplaceAll(out, v, "***")
			r.count += int64(cnt)
		}
	}
	return out
}

// Redactor count reader (separate, does not mutate).
func (r *redactor) redactBytes(b []byte) []byte {
	if r == nil || len(r.values) == 0 {
		return b
	}
	s := string(b)
	s = r.redact(s)
	return []byte(s)
}

// redactingWriter wraps a writer and redacts secret values before writing.
type redactingWriter struct {
	w io.Writer
	r *redactor
}

func (rw *redactingWriter) Write(p []byte) (int, error) {
	if rw.r == nil || len(rw.r.values) == 0 {
		return rw.w.Write(p)
	}
	out := rw.r.redactBytes(p)
	_, err := rw.w.Write(out)
	// Return original p length so the caller sees the logical bytes accepted.
	return len(p), err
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
	mu  sync.Mutex
	f   *os.File
	red *redactor
	ts  time.Time
}

func (w *eventWriter) write(ev map[string]interface{}) {
	w.mu.Lock()
	defer w.mu.Unlock()
	now := time.Now().UTC()
	if !w.ts.IsZero() && !now.After(w.ts) {
		now = w.ts.Add(time.Millisecond)
	}
	w.ts = now
	ev["ts"] = now.Format(rfc3339Milli)
	b, _ := json.Marshal(ev)
	if w.red != nil {
		b = w.red.redactBytes(b)
	}
	w.f.Write(b)
	w.f.Write([]byte("\n"))
	w.f.Sync()
}

func nowTS() string {
	return time.Now().UTC().Format(rfc3339Milli)
}

func parseOutputObject(data []byte) (map[string]interface{}, error) {
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.UseNumber()
	tok, err := dec.Token()
	if err != nil {
		return nil, err
	}
	delim, ok := tok.(json.Delim)
	if !ok || delim != '{' {
		return nil, fmt.Errorf("output.json must be an object")
	}
	obj := map[string]interface{}{}
	seen := map[string]bool{}
	for dec.More() {
		keyTok, err := dec.Token()
		if err != nil {
			return nil, err
		}
		key, ok := keyTok.(string)
		if !ok {
			return nil, fmt.Errorf("output.json key must be string")
		}
		if seen[key] {
			return nil, fmt.Errorf("duplicate key: %s", key)
		}
		seen[key] = true
		var raw json.RawMessage
		if err := dec.Decode(&raw); err != nil {
			return nil, err
		}
		valDec := json.NewDecoder(bytes.NewReader(raw))
		valDec.UseNumber()
		var v interface{}
		if err := valDec.Decode(&v); err != nil {
			return nil, err
		}
		if !isValidOutputValue(v) {
			return nil, fmt.Errorf("invalid value for key: %s", key)
		}
		obj[key] = v
	}
	tok, err = dec.Token()
	if err != nil {
		return nil, err
	}
	delim, ok = tok.(json.Delim)
	if !ok || delim != '}' {
		return nil, fmt.Errorf("output.json must end with object")
	}
	if _, err := dec.Token(); err != io.EOF {
		if err == nil {
			return nil, fmt.Errorf("extra data after output.json object")
		}
		return nil, err
	}
	return obj, nil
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
	maxPar      int
	runID       string
	onlyStep    []string
	skipStep    []string
	noCache     bool
	slotsSet    bool
	slotsCPU    int
	slotsMem    int
	resume      string
	dryRun      bool
	params      map[string]string // F22
	paramOrder  []string          // F22 declared order
	paramRaw    []string          // raw KEY=VAL for diagnostics
}

// Builtin variable names that --param cannot shadow (F22).
var builtinVarNames = map[string]bool{
	"FLOWR_RUN_ID":       true,
	"FLOWR_WORKFLOW":     true,
	"FLOWR_STEP":         true,
	"FLOWR_FOREACH_IDX":  true,
	"FLOWR_FOREACH_ITEM": true,
}

func isBuiltinParamName(k string) bool {
	if builtinVarNames[k] {
		return true
	}
	if strings.HasPrefix(k, "FLOWR_MATRIX_") {
		return true
	}
	return false
}

// Global params resolver (F22). Set by runWorkflow/cmdGraph, nil otherwise.
var globalParams map[string]string

// F21 live counter: incremented each time a step_timeout event is emitted.
// Reset at the start of each run.
var liveTimeoutEventCount int
var liveTimeoutMu sync.Mutex

func bumpTimeoutCount() int {
	liveTimeoutMu.Lock()
	defer liveTimeoutMu.Unlock()
	liveTimeoutEventCount++
	return liveTimeoutEventCount
}

func paramsResolver(name string) (string, bool) {
	if globalParams == nil {
		return "", false
	}
	v, ok := globalParams[name]
	return v, ok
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
		case a == "--dry-run":
			opts.dryRun = true
			i++
		case a == "--resume":
			if i+1 >= len(args) {
				exitf(4, "--resume needs a value")
			}
			opts.resume = args[i+1]
			i += 2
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
		case a == "--param":
			if i+1 >= len(args) {
				exitf(4, "--param needs a value")
			}
			raw := args[i+1]
			eq := strings.IndexByte(raw, '=')
			if eq <= 0 {
				exitf(4, "invalid --param: %s", raw)
			}
			k := raw[:eq]
			v := raw[eq+1:]
			if !identRe.MatchString(k) {
				exitf(4, "invalid --param: %s", raw)
			}
			if strings.Contains(v, "\x00") {
				exitf(4, "--param value contains NUL: %s", k)
			}
			if opts.params == nil {
				opts.params = map[string]string{}
			}
			if _, dup := opts.params[k]; dup {
				exitf(4, "duplicate --param key: %s", k)
			}
			if isBuiltinParamName(k) {
				exitf(4, "--param shadows builtin: %s", k)
			}
			opts.params[k] = v
			opts.paramOrder = append(opts.paramOrder, k)
			opts.paramRaw = append(opts.paramRaw, raw)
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
	if opts.dryRun && opts.resume != "" {
		exitf(4, "--dry-run cannot be combined with --resume")
	}
	if opts.resume != "" {
		if wfPath != "" {
			exitf(4, "--resume does not accept a workflow argument")
		}
		if opts.runID == "" {
			exitf(4, "--resume requires --run-id")
		}
		if opts.runID == opts.resume {
			exitf(4, "--run-id must differ from --resume")
		}
		priorDir := filepath.Join(".flowr", "runs", opts.resume)
		if info, err := os.Stat(priorDir); err != nil || !info.IsDir() {
			exitf(5, "cannot resume: %s", priorDir)
		}
		snapPath := filepath.Join(priorDir, "workflow.yaml.snapshot")
		reportPath := filepath.Join(priorDir, "report.json")
		if _, err := os.Stat(snapPath); err != nil {
			exitf(5, "cannot resume: %s", snapPath)
		}
		if _, err := os.Stat(reportPath); err != nil {
			exitf(5, "cannot resume: %s", reportPath)
		}
		data, err := os.ReadFile(snapPath)
		if err != nil {
			exitf(5, "cannot resume: %v", err)
		}
		tmp, err := os.CreateTemp("", "flowr-resume-*.yaml")
		if err != nil {
			exitf(1, "cannot create temp: %v", err)
		}
		_, _ = tmp.Write(data)
		_ = tmp.Close()
		defer os.Remove(tmp.Name())
		runWorkflow(tmp.Name(), opts, data)
		return
	}
	if wfPath == "" {
		exitf(4, "usage: flowr run <workflow.yaml> [flags]")
	}
	runWorkflow(wfPath, opts, nil)
}

// runWorkflow optionally accepts pre-read bytes of the workflow (for replay).
func runWorkflow(wfPath string, opts runOpts, preloadedBytes []byte) {
	// F21: reset live timeout counter for this run.
	liveTimeoutEventCount = 0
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

	// ---- Secrets (F18): build resolver & redactor from declared keys. ----
	sr := &secretResolverT{known: map[string]bool{}, values: map[string]string{}}
	for _, k := range wf.SecretKeys {
		sr.known[k] = true
		if v, ok := os.LookupEnv(k); ok {
			sr.values[k] = v
		} else {
			sr.values[k] = ""
		}
	}
	globalSecretResolver = sr

	// ---- F22: install params, validating against secret names. ----
	for _, k := range opts.paramOrder {
		if sr.known[k] {
			exitf(4, "--param shadows declared secret: %s", k)
		}
	}
	globalParams = opts.params

	validateStepOutputRefs(wf)
	eg := expand(wf)
	a := analyze(eg)
	if len(a.issues) > 0 {
		exitf(3, "unknown needs references present")
	}
	if len(a.cycles) > 0 {
		exitf(2, "workflow contains a cycle")
	}

	// ---- Build the redactor (longer values first, non-empty only). ----
	secretValsRaw := []string{}
	for _, k := range wf.SecretKeys {
		if v := sr.values[k]; v != "" {
			secretValsRaw = append(secretValsRaw, v)
		}
	}
	red := newRedactor(secretValsRaw)
	globalSinkRedactor = red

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

	// Build parent env early (needed by dry-run and normal path).
	parentEnvEarly := map[string]string{}
	for _, e := range os.Environ() {
		p := strings.SplitN(e, "=", 2)
		if len(p) == 2 {
			parentEnvEarly[p[0]] = p[1]
		}
	}

	// Validate hooks before any live-run directory is created.
	hookBuiltins := map[string]string{
		"FLOWR_RUN_ID":   runID,
		"FLOWR_WORKFLOW": absWF,
	}
	hookResolvers := []func(string) (string, bool){
		paramsResolver,
		func(n string) (string, bool) { v, ok := wf.Env[n]; return v, ok },
		func(n string) (string, bool) { v, ok := parentEnvEarly[n]; return v, ok },
		func(n string) (string, bool) { v, ok := hookBuiltins[n]; return v, ok },
	}
	var interpOnStart, interpOnSuccess, interpOnFailure string
	if wf.Hooks.HasOnStart {
		s, e := interpolate(wf.Hooks.OnStartCmd, hookResolvers)
		if e != nil {
			exitf(4, "%s", e.Error())
		}
		interpOnStart = s
	}
	if wf.Hooks.HasOnSuccess {
		s, e := interpolate(wf.Hooks.OnSuccessCmd, hookResolvers)
		if e != nil {
			exitf(4, "%s", e.Error())
		}
		interpOnSuccess = s
	}
	if wf.Hooks.HasOnFailure {
		s, e := interpolate(wf.Hooks.OnFailureCmd, hookResolvers)
		if e != nil {
			exitf(4, "%s", e.Error())
		}
		interpOnFailure = s
	}

	// ---- F20: --dry-run ----
	if opts.dryRun {
		if err := os.MkdirAll(runDir, 0o755); err != nil {
			exitf(1, "cannot create run dir: %v", err)
		}
		if err := os.WriteFile(filepath.Join(runDir, "workflow.yaml.snapshot"), rawBytes, 0o644); err != nil {
			exitf(1, "cannot write workflow snapshot: %v", err)
		}
		runDryRun(wfPath, absWF, runDir, runID, opts, wf, eg, onlyExp, skipExp, parentEnvEarly, poolCPU, poolMem, red)
		return
	}

	if err := os.MkdirAll(stepsDir, 0o755); err != nil {
		exitf(1, "cannot create run dir: %v", err)
	}
	if err := os.WriteFile(filepath.Join(runDir, "workflow.yaml.snapshot"), rawBytes, 0o644); err != nil {
		exitf(1, "cannot write workflow snapshot: %v", err)
	}

	// --- Resume: load prior report for inherited steps ---
	priorStepStatuses := map[string]string{}
	priorOutputs := map[string]map[string]interface{}{}
	resumeActive := opts.resume != ""
	if resumeActive {
		priorReportPath := filepath.Join(".flowr", "runs", opts.resume, "report.json")
		data, err := os.ReadFile(priorReportPath)
		if err != nil {
			exitf(5, "cannot resume: %v", err)
		}
		var priorRep map[string]interface{}
		if err := json.Unmarshal(data, &priorRep); err != nil {
			exitf(5, "cannot parse prior report.json: %v", err)
		}
		if stepsObj, ok := priorRep["steps"].(map[string]interface{}); ok {
			for nm, entry := range stepsObj {
				e, ok := entry.(map[string]interface{})
				if !ok {
					continue
				}
				if st, ok := e["status"].(string); ok {
					priorStepStatuses[nm] = st
				}
			}
		}
		priorStepsDir := filepath.Join(".flowr", "runs", opts.resume, "steps")
		for nm, st := range priorStepStatuses {
			if st == "ok" || st == "cached" || st == "conditionally_skipped" || st == "skipped" {
				src := filepath.Join(priorStepsDir, nm, "output.json")
				if data, err := os.ReadFile(src); err == nil {
					data = red.redactBytes(data)
					if obj, err := parseOutputObject(data); err == nil {
						priorOutputs[nm] = obj
						newDir := filepath.Join(stepsDir, nm)
						_ = os.MkdirAll(newDir, 0o755)
						_ = os.WriteFile(filepath.Join(newDir, "output.json"), data, 0o644)
					}
				}
			}
		}
	}

	parentEnv := parentEnvEarly
	preparedCmd := make([]string, len(eg.Steps))
	preparedPipe := make([][]string, len(eg.Steps))
	preparedEnv := make([]map[string]string, len(eg.Steps))
	preparedHashEnv := make([]map[string]string, len(eg.Steps))
	preparedWhen := make([]string, len(eg.Steps))
	preparedWhenBool := make([]bool, len(eg.Steps))
	preparedWhenDeferred := make([]bool, len(eg.Steps))
	prepareIdx := func(i int) {
		st := eg.Steps[i]
		if st.IsForeachBase {
			return
		}
		c, p, env, hashEnv, err := resolveEffective(&st, runID, parentEnv)
		if err != nil {
			exitf(4, "%s", err.Error())
		}
		preparedCmd[i] = c
		preparedPipe[i] = p
		preparedEnv[i] = env
		preparedHashEnv[i] = hashEnv
		if st.HasWhen {
			builtins := map[string]string{
				"FLOWR_STEP":   st.Name,
				"FLOWR_RUN_ID": runID,
			}
			for k, v := range st.MatrixVals {
				builtins["FLOWR_MATRIX_"+k] = v
			}
			if st.IsForeachCell {
				builtins["FLOWR_FOREACH_IDX"] = strconv.Itoa(st.ForeachIdx)
				builtins["FLOWR_FOREACH_ITEM"] = st.ForeachItem
			}
			resolvers := []func(string) (string, bool){
				func(n string) (string, bool) { v, ok := env[n]; return v, ok },
				paramsResolver,
				func(n string) (string, bool) { v, ok := parentEnv[n]; return v, ok },
				func(n string) (string, bool) { v, ok := builtins[n]; return v, ok },
			}
			interp, e := interpolate(st.When, resolvers)
			if e != nil {
				exitf(4, "%s", e.Error())
			}
			if strings.Contains(interp, "${step.") {
				preparedWhen[i] = interp
				preparedWhenDeferred[i] = true
			} else {
				b, ee := evalWhen(interp)
				if ee != nil {
					exitf(4, "%s", ee.Error())
				}
				preparedWhen[i] = interp
				preparedWhenBool[i] = b
			}
		}
	}
	for i := range eg.Steps {
		prepareIdx(i)
	}

	evF, err := os.Create(filepath.Join(runDir, "events.ndjson"))
	if err != nil {
		exitf(1, "cannot create events.ndjson: %v", err)
	}
	defer evF.Close()
	ew := &eventWriter{f: evF, red: red}
	if !resumeActive {
		ew.write(map[string]interface{}{
			"ts":           nowTS(),
			"event":        "run_started",
			"run_id":       runID,
			"max_parallel": opts.maxPar,
		})
	} else {
		oldEventsPath := filepath.Join(".flowr", "runs", opts.resume, "events.ndjson")
		if data, err := os.ReadFile(oldEventsPath); err == nil && len(data) > 0 {
			data = red.redactBytes(data)
			_, _ = evF.Write(data)
			if data[len(data)-1] != '\n' {
				_, _ = evF.Write([]byte("\n"))
			}
			_ = evF.Sync()
		}
	}
	// run_resumed event emitted later, after we classify inherited vs rerun.

	// Hook execution records.
	type hookRecord struct {
		Executed   bool
		ExitCode   *int
		DurationMs int64
	}
	hookResults := map[string]*hookRecord{
		"on_start":   {},
		"on_success": {},
		"on_failure": {},
	}

	runHook := func(name, cmdStr string) int {
		hooksDir := filepath.Join(runDir, "hooks")
		_ = os.MkdirAll(hooksDir, 0o755)
		stdoutF, _ := os.Create(filepath.Join(hooksDir, name+".stdout"))
		stderrF, _ := os.Create(filepath.Join(hooksDir, name+".stderr"))
		ew.write(map[string]interface{}{
			"ts":    nowTS(),
			"event": "hook_started",
			"hook":  name,
		})
		t0 := time.Now()
		cmd := exec.Command("bash", "-lc", cmdStr)
		if red != nil && len(red.values) > 0 {
			cmd.Stdout = &redactingWriter{w: stdoutF, r: red}
			cmd.Stderr = &redactingWriter{w: stderrF, r: red}
		} else {
			cmd.Stdout = stdoutF
			cmd.Stderr = stderrF
		}
		// Same env as parent.
		cmd.Env = os.Environ()
		err := cmd.Run()
		dur := time.Since(t0).Milliseconds()
		ec := 0
		if err != nil {
			if ee, ok := err.(*exec.ExitError); ok {
				ec = ee.ExitCode()
				if ec < 0 {
					ec = 1
				}
			} else {
				ec = 1
			}
		}
		_ = stdoutF.Close()
		_ = stderrF.Close()
		ew.write(map[string]interface{}{
			"ts":          nowTS(),
			"event":       "hook_finished",
			"hook":        name,
			"exit_code":   ec,
			"duration_ms": dur,
		})
		ecCopy := ec
		hookResults[name].Executed = true
		hookResults[name].ExitCode = &ecCopy
		hookResults[name].DurationMs = dur
		return ec
	}

	// Emit run_resumed event if this is a resume invocation.
	if resumeActive {
		inheritedNames := []string{}
		rerunNames := []string{}
		for _, st := range eg.Steps {
			if prior, ok := priorStepStatuses[st.Name]; ok {
				switch prior {
				case "ok", "cached", "conditionally_skipped", "skipped":
					inheritedNames = append(inheritedNames, st.Name)
				case "failed", "cancelled":
					rerunNames = append(rerunNames, st.Name)
				}
			}
		}
		sort.Strings(inheritedNames)
		sort.Strings(rerunNames)
		ew.write(map[string]interface{}{
			"ts":              nowTS(),
			"event":           "run_resumed",
			"run_id":          runID,
			"resumed_from":    opts.resume,
			"max_parallel":    opts.maxPar,
			"inherited_steps": inheritedNames,
			"rerun_steps":     rerunNames,
		})
	}

	// F22: emit run_params event immediately after run_started / run_resumed,
	// before any hook events.
	{
		paramsMap := map[string]string{}
		for k, v := range opts.params {
			paramsMap[k] = v
		}
		ew.write(map[string]interface{}{
			"ts":     nowTS(),
			"event":  "run_params",
			"params": paramsMap,
		})
	}

	// Run on_start hook now, before any scheduling. If it fails, abort.
	onStartFailed := false
	if wf.Hooks.HasOnStart {
		rc := runHook("on_start", interpOnStart)
		if rc != 0 {
			onStartFailed = true
		}
	}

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
	// stepOutputs tracks expanded name -> parsed output.json contents (live-loaded during the run).
	stepOutputs := map[string]map[string]interface{}{}
	// Seed from prior-run inherited outputs.
	for k, v := range priorOutputs {
		stepOutputs[k] = v
	}
	// outputsSpec supports second-pass interpolation lookups.
	outSpec := &outputsSpec{
		baseAxes:  map[string][]string{},
		isForeach: map[string]bool{},
		outputs:   stepOutputs,
	}
	for _, srcSt := range wf.Steps {
		if len(srcSt.Matrix) > 0 {
			axes := make([]string, 0, len(srcSt.Matrix))
			for _, ax := range srcSt.Matrix {
				axes = append(axes, ax.Name)
			}
			sort.Strings(axes)
			outSpec.baseAxes[srcSt.Name] = axes
		}
		if srcSt.HasForeach {
			outSpec.isForeach[srcSt.Name] = true
		}
	}
	inheritedCount := 0
	rerunCount := 0
	for _, st := range eg.Steps {
		status[st.Name] = "pending"
		results[st.Name] = &stepResult{Name: st.Name, Status: "pending", RetryAttempts: []int{}}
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
		// Apply resume inheritance (only if not overridden by --only/--skip).
		if resumeActive {
			if prior, ok := priorStepStatuses[st.Name]; ok {
				switch prior {
				case "ok", "cached", "conditionally_skipped", "skipped":
					if status[st.Name] == "pending" {
						status[st.Name] = "inherited"
						r := results[st.Name]
						r.Status = "inherited"
						r.OriginalStatus = prior
						r.Attempts = 0
						r.ExitCode = nil
						r.DurationMs = 0
						r.StartedAt = nil
						r.EndedAt = nil
						// Preserve cache_key from prior if present
						// (we'll repopulate from prior report below if needed).
						inheritedCount++
					}
				case "failed", "cancelled":
					rerunCount++
				}
			}
		}
	}

	// If on_start hook failed, cancel every pending step.
	if onStartFailed {
		for _, st := range eg.Steps {
			if status[st.Name] == "pending" {
				status[st.Name] = "cancelled"
				results[st.Name].Status = "cancelled"
			}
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

	type resolvedReadyState struct {
		cmdKey   string
		cmdRun   string
		pipeRun  []string
		envRun   map[string]string
		envHash  map[string]string
		whenExpr string
		whenBool bool
	}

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

	resolveReadyState := func(name string) (resolvedReadyState, error) {
		idx := eg.NameToIdx[name]
		st := &eg.Steps[idx]
		state := resolvedReadyState{
			cmdRun:  preparedCmd[idx],
			cmdKey:  preparedCmd[idx],
			pipeRun: append([]string(nil), preparedPipe[idx]...),
			envRun:  cloneStrMap(preparedEnv[idx]),
			envHash: cloneStrMap(preparedHashEnv[idx]),
		}
		if strings.Contains(state.cmdRun, "${step.") {
			resolved, e := secondPassInterpolate(state.cmdRun, st.MatrixVals, outSpec)
			if e != nil {
				return resolvedReadyState{}, e
			}
			state.cmdRun = resolved
		}
		for i, ps := range state.pipeRun {
			if strings.Contains(ps, "${step.") {
				resolved, e := secondPassInterpolate(ps, st.MatrixVals, outSpec)
				if e != nil {
					return resolvedReadyState{}, e
				}
				state.pipeRun[i] = resolved
			}
		}
		if st.HasPipe {
			if b, err := json.Marshal(state.pipeRun); err == nil {
				state.cmdKey = string(b)
			}
		} else {
			state.cmdKey = state.cmdRun
		}
		for k, v := range state.envRun {
			if strings.Contains(v, "${step.") {
				resolved, e := secondPassInterpolate(v, st.MatrixVals, outSpec)
				if e != nil {
					return resolvedReadyState{}, e
				}
				state.envRun[k] = resolved
			}
		}
		for k, v := range state.envHash {
			if strings.Contains(v, "${step.") {
				resolved, e := secondPassInterpolate(v, st.MatrixVals, outSpec)
				if e != nil {
					return resolvedReadyState{}, e
				}
				state.envHash[k] = resolved
			}
		}
		if st.HasWhen {
			state.whenExpr = preparedWhen[idx]
			if preparedWhenDeferred[idx] {
				resolved, e := secondPassInterpolate(state.whenExpr, st.MatrixVals, outSpec)
				if e != nil {
					return resolvedReadyState{}, e
				}
				state.whenExpr = resolved
				b, ee := evalWhen(state.whenExpr)
				if ee != nil {
					return resolvedReadyState{}, ee
				}
				state.whenBool = b
			} else {
				state.whenBool = preparedWhenBool[idx]
			}
		}
		return state, nil
	}

	startStep := func(name string, resolved resolvedReadyState) {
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
			r := runExpStep(ctxRun, st, resolved.cmdRun, resolved.pipeRun, resolved.envRun, runDir, ew, &mu, runningProcs, resourcesActive)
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
					stderrf("step %s: missing declared output: %s\n", name, missing)
				} else if !opts.noCache && results[name].CacheKey != "" {
					_ = writeCache(&cacheEntry{
						Key:       results[name].CacheKey,
						CreatedAt: nowTS(),
						Outputs:   outHashes,
					})
				}
			}
			// F19: Collect artifacts if step is still ok and has declared artifacts.
			if results[name].Status == "ok" && len(st.Artifacts) > 0 {
				artDir := filepath.Join(runDir, "artifacts", name)
				arList := []artifactReport{}
				missingRequired := ""
				for _, a := range st.Artifacts {
					entry := artifactReport{Name: a.Name, Path: a.Path, Required: a.Required}
					info, err := os.Stat(a.Path)
					regular := err == nil && info.Mode().IsRegular()
					if regular {
						// Copy verbatim
						if err := os.MkdirAll(artDir, 0o755); err == nil {
							data, e := os.ReadFile(a.Path)
							if e == nil {
								if e2 := os.WriteFile(filepath.Join(artDir, a.Name), data, 0o644); e2 == nil {
									h := sha256.Sum256(data)
									entry.Present = true
									entry.Size = int64(len(data))
									entry.Sha256 = hex.EncodeToString(h[:])
									ew.write(map[string]interface{}{
										"ts":     nowTS(),
										"event":  "step_artifact",
										"step":   name,
										"name":   a.Name,
										"path":   a.Path,
										"size":   entry.Size,
										"sha256": entry.Sha256,
									})
								}
							}
						}
					} else {
						if a.Required && missingRequired == "" {
							missingRequired = a.Name
						}
					}
					arList = append(arList, entry)
				}
				results[name].Artifacts = arList
				if missingRequired != "" {
					results[name].Status = "failed"
					status[name] = "failed"
					if results[name].Error == "" {
						results[name].Error = "missing_artifact"
					}
				}
			}

			// F16: Load structured output.json if step succeeded.
			if results[name].Status == "ok" {
				outPath := filepath.Join(stepsDir, name, "output.json")
				if data, err := os.ReadFile(outPath); err == nil {
					data = red.redactBytes(data)
					_ = os.WriteFile(outPath, data, 0o644)
					obj, jerr := parseOutputObject(data)
					if jerr != nil {
						results[name].Status = "failed"
						status[name] = "failed"
						results[name].Error = "bad_output_json"
						stderrf("step %s: bad_output_json: %v\n", name, jerr)
					} else {
						badKey := ""
						for k := range obj {
							if !identRe.MatchString(k) {
								badKey = k
								break
							}
						}
						if badKey != "" {
							results[name].Status = "failed"
							status[name] = "failed"
							results[name].Error = "bad_output_json"
							stderrf("step %s: bad_output_json (key=%s)\n", name, badKey)
						} else {
							stepOutputs[name] = obj
							keys := make([]string, 0, len(obj))
							for k := range obj {
								keys = append(keys, k)
							}
							sort.Strings(keys)
							ew.write(map[string]interface{}{
								"ts":    nowTS(),
								"event": "step_output_loaded",
								"step":  name,
								"keys":  keys,
							})
						}
					}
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
	cacheCheck := func(st *ExpStep, resolved resolvedReadyState) (bool, string, string) {
		if !(len(st.Inputs) > 0 || len(st.Outputs) > 0) {
			return false, "", ""
		}
		key, _, err := computeCacheKey(resolved.cmdKey, resolved.envHash, st.MatrixVals, st.Inputs, st.Outputs)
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

	// markCondSkipped: mark a step as conditionally_skipped, emit event, treat its
	// dependents as free to proceed (no transitive skip).
	markCondSkipped := func(name string, whenExpr string) {
		results[name].Status = "conditionally_skipped"
		results[name].Attempts = 0
		results[name].ExitCode = nil
		results[name].DurationMs = 0
		results[name].StartedAt = nil
		results[name].EndedAt = nil
		results[name].CacheKey = ""
		results[name].Cacheable = false
		results[name].WhenExpr = whenExpr
		status[name] = "conditionally_skipped"
		// ensure step dir + meta.json exists later
		dir := filepath.Join(stepsDir, name)
		_ = os.MkdirAll(dir, 0o755)
		ew.write(map[string]interface{}{
			"ts":    nowTS(),
			"event": "step_conditionally_skipped",
			"step":  name,
			"when":  whenExpr,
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
		stderrf("step %s: %s\n", name, msg)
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
			for i := 0; i < len(eg.Steps); i++ {
				st := eg.Steps[i]
				if status[st.Name] != "pending" {
					continue
				}
				ok := true
				for d := range remainingDeps[st.Name] {
					ds := status[d]
					if ds != "ok" && ds != "cached" && ds != "conditionally_skipped" && ds != "inherited" {
						ok = false
						break
					}
				}
				if ok {
					ready = append(ready, st.Name)
				}
			}
			sort.Strings(ready)
			resolvedReady := map[string]resolvedReadyState{}

			// F15: Expand any ready foreach-base steps.
			for i, name := range ready {
				if name == "" {
					continue
				}
				idx := eg.NameToIdx[name]
				bst := &eg.Steps[idx]
				if !bst.IsForeachBase {
					continue
				}
				// Find the source step for foreach spec.
				var srcSt *SrcStep
				for si := range wf.Steps {
					if wf.Steps[si].Name == name {
						srcSt = &wf.Steps[si]
						break
					}
				}
				if srcSt == nil {
					continue
				}
				// Resolve items.
				items, eerr := resolveForeachItems(srcSt, bst, preparedEnv[idx], stepOutputs, parentEnv)
				if eerr != "" {
					// Mark as failed.
					now := time.Now().UTC()
					e := now
					results[name].Status = "failed"
					results[name].StartedAt = &now
					results[name].EndedAt = &e
					status[name] = "failed"
					results[name].Error = eerr
					stderrf("step %s: %s\n", name, eerr)
					ready[i] = ""
					skipSubtree(name, "dependency_failed")
					continue
				}
				if len(items) == 0 {
					// Empty foreach: mark skipped.
					now := time.Now().UTC()
					e := now
					results[name].Status = "skipped"
					results[name].StartedAt = &now
					results[name].EndedAt = &e
					status[name] = "skipped"
					skipReason[name] = "empty_foreach"
					ew.write(map[string]interface{}{
						"ts":     nowTS(),
						"event":  "step_skipped",
						"step":   name,
						"reason": "empty_foreach",
					})
					// Dependents that needed this base: treat skipped as dep_failed? Per spec, dependents are "skipped: parent_empty_foreach".
					// Use skipSubtree with reason.
					skipSubtreeReason := "parent_empty_foreach"
					queue := []string{name}
					for len(queue) > 0 {
						n := queue[0]
						queue = queue[1:]
						for _, ch := range dependents[n] {
							if status[ch] == "pending" {
								status[ch] = "skipped"
								results[ch].Status = "skipped"
								skipReason[ch] = skipSubtreeReason
								ew.write(map[string]interface{}{
									"ts":     nowTS(),
									"event":  "step_skipped",
									"step":   ch,
									"reason": skipSubtreeReason,
								})
								queue = append(queue, ch)
							}
						}
					}
					ready[i] = ""
					continue
				}
				// Expand: create cell ExpSteps.
				cellNames := []string{}
				for ci, item := range items {
					cellNm := fmt.Sprintf("%s[idx=%d]", name, ci)
					newCell := ExpStep{
						Name:          cellNm,
						BaseName:      name,
						Cmd:           bst.Cmd,
						Pipe:          append([]string(nil), bst.Pipe...),
						HasPipe:       bst.HasPipe,
						StepEnv:       cloneStrMap(bst.StepEnv),
						StepEnvOrd:    append([]string(nil), bst.StepEnvOrd...),
						WFEnv:         bst.WFEnv,
						Retries:       bst.Retries,
						HasRetryBlk:   bst.HasRetryBlk,
						Retry:         bst.Retry,
						TimeoutMs:     bst.TimeoutMs,
						OnFailure:     bst.OnFailure,
						MatrixVals:    map[string]string{},
						Inputs:        append([]string(nil), bst.Inputs...),
						Outputs:       append([]string(nil), bst.Outputs...),
						UsesCPU:       bst.UsesCPU,
						UsesMem:       bst.UsesMem,
						HasUses:       bst.HasUses,
						SrcIndex:      bst.SrcIndex,
						When:          bst.When,
						HasWhen:       bst.HasWhen,
						IsForeachCell: true,
						ForeachIdx:    ci,
						ForeachItem:   item,
						Needs:         append([]string(nil), bst.Needs...),
					}
					eg.Steps = append(eg.Steps, newCell)
					newIdx := len(eg.Steps) - 1
					eg.NameToIdx[cellNm] = newIdx
					cellNames = append(cellNames, cellNm)
					// Grow parallel slices
					preparedCmd = append(preparedCmd, "")
					preparedPipe = append(preparedPipe, nil)
					preparedEnv = append(preparedEnv, nil)
					preparedHashEnv = append(preparedHashEnv, nil)
					preparedWhen = append(preparedWhen, "")
					preparedWhenBool = append(preparedWhenBool, false)
					preparedWhenDeferred = append(preparedWhenDeferred, false)
					prepareIdx(newIdx)
					status[cellNm] = "pending"
					results[cellNm] = &stepResult{Name: cellNm, Status: "pending", RetryAttempts: []int{}, IsForeachCell: true, ForeachIdx: ci, ForeachItem: item, BaseName: name}
					results[cellNm].Cacheable = len(newCell.Inputs) > 0 || len(newCell.Outputs) > 0
					rs := map[string]bool{}
					for _, d := range newCell.Needs {
						rs[d] = true
						dependents[d] = append(dependents[d], cellNm)
					}
					remainingDeps[cellNm] = rs
				}
				// Rewire dependents of base: replace base in their needs/remainingDeps with cell names.
				baseDependents := append([]string(nil), dependents[name]...)
				for _, ch := range baseDependents {
					chIdx, ok := eg.NameToIdx[ch]
					if !ok {
						continue
					}
					// Skip self (cells just appended also list base as need)
					if eg.Steps[chIdx].IsForeachCell && eg.Steps[chIdx].BaseName == name {
						// keep needs=base so it waits for base to go "ok"
						continue
					}
					newNeeds := []string{}
					for _, d := range eg.Steps[chIdx].Needs {
						if d == name {
							newNeeds = append(newNeeds, cellNames...)
						} else {
							newNeeds = append(newNeeds, d)
						}
					}
					eg.Steps[chIdx].Needs = newNeeds
					// Rebuild remainingDeps
					newRS := map[string]bool{}
					for _, d := range newNeeds {
						if status[d] != "ok" && status[d] != "cached" && status[d] != "conditionally_skipped" && status[d] != "inherited" {
							newRS[d] = true
						}
					}
					remainingDeps[ch] = newRS
					for _, cn := range cellNames {
						dependents[cn] = append(dependents[cn], ch)
					}
				}
				// Emit event.
				sortedCells := append([]string(nil), cellNames...)
				sort.Strings(sortedCells)
				ew.write(map[string]interface{}{
					"ts":    nowTS(),
					"event": "step_foreach_expanded",
					"step":  name,
					"cells": sortedCells,
					"items": items,
				})
				// Base step is synthetic; mark as ok with zero duration.
				nowUTC := time.Now().UTC()
				endUTC := nowUTC
				results[name].Status = "ok"
				results[name].StartedAt = &nowUTC
				results[name].EndedAt = &endUTC
				results[name].DurationMs = 0
				results[name].Attempts = 0
				zero := 0
				results[name].ExitCode = &zero
				status[name] = "ok"
				ready[i] = ""
			}

			// First pass: any step with a `when` that evaluated to false is
			// conditionally_skipped before cache lookup or scheduling.
			for i, name := range ready {
				if name == "" {
					continue
				}
				idx := eg.NameToIdx[name]
				st := &eg.Steps[idx]
				if st.IsForeachBase {
					continue
				}
				resolved, err := resolveReadyState(name)
				if err != nil {
					results[name].Status = "failed"
					status[name] = "failed"
					results[name].Error = "missing_step_output"
					stderrf("step %s: %s\n", name, err.Error())
					orderAttempted = append(orderAttempted, name)
					cacheMisses = append(cacheMisses, name)
					ready[i] = ""
					if st.OnFailure == "halt" {
						beginHalting()
						break
					}
					skipSubtree(name, "dependency_failed")
					continue
				}
				resolvedReady[name] = resolved
				if st.HasWhen && !resolved.whenBool {
					markCondSkipped(name, resolved.whenExpr)
					ready[i] = ""
				}
			}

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
					resolved := resolvedReady[name]
					hit, key, errmsg := cacheCheck(st, resolved)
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
					startStep(name, resolvedReady[name])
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

		name := <-done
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
				halted = true
				cancelRun()
				toTerm := []*procHandleStub{}
				for _, ph := range runningProcs {
					toTerm = append(toTerm, ph)
				}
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

	// Execute completion hook (on_success or on_failure) before run_finished.
	if !onStartFailed {
		if globalStatus == "ok" && wf.Hooks.HasOnSuccess {
			runHook("on_success", interpOnSuccess)
		} else if globalStatus == "failed" && wf.Hooks.HasOnFailure {
			runHook("on_failure", interpOnFailure)
		}
	} else {
		// on_start aborted; run is failed. Neither on_success nor on_failure fires.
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
		if red != nil {
			b = red.redactBytes(b)
		}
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

	// Build hooks report field.
	hookEntry := func(hr *hookRecord) map[string]interface{} {
		if hr == nil || !hr.Executed {
			return map[string]interface{}{
				"executed":    false,
				"exit_code":   nil,
				"duration_ms": 0,
			}
		}
		var ec interface{} = nil
		if hr.ExitCode != nil {
			ec = *hr.ExitCode
		}
		return map[string]interface{}{
			"executed":    true,
			"exit_code":   ec,
			"duration_ms": hr.DurationMs,
		}
	}
	hooksReport := map[string]interface{}{
		"on_start":   hookEntry(hookResults["on_start"]),
		"on_success": hookEntry(hookResults["on_success"]),
		"on_failure": hookEntry(hookResults["on_failure"]),
	}

	// Build step_outputs map (public, always present; {} default).
	publicStepOutputs := map[string]interface{}{}
	for k, v := range stepOutputs {
		if v == nil {
			continue
		}
		publicStepOutputs[k] = v
	}
	var resumedFromVal interface{} = nil
	if resumeActive {
		resumedFromVal = opts.resume
	}
	// Secrets field.
	declaredSecrets := append([]string(nil), wf.SecretKeys...)
	sort.Strings(declaredSecrets)
	if declaredSecrets == nil {
		declaredSecrets = []string{}
	}
	redactionsApplied := int64(0)
	if red != nil {
		redactionsApplied = red.count
	}
	secretsReport := map[string]interface{}{
		"declared":           declaredSecrets,
		"redactions_applied": redactionsApplied,
	}
	// artifacts_summary field.
	collected := 0
	missingOpt := 0
	missingReq := 0
	for _, st := range eg.Steps {
		r := results[st.Name]
		if r == nil {
			continue
		}
		neutral := r.Status == "skipped" || r.Status == "cached" ||
			r.Status == "cancelled" || r.Status == "conditionally_skipped" ||
			r.Status == "inherited"
		if neutral {
			continue
		}
		for _, a := range r.Artifacts {
			if a.Present {
				collected++
			} else if a.Required {
				missingReq++
			} else {
				missingOpt++
			}
		}
	}
	artifactsSummary := map[string]int{
		"collected":        collected,
		"missing_optional": missingOpt,
		"missing_required": missingReq,
	}
	// F21 timeouts_summary: count step_timeout events (equivalent: sum per-step
	// attempt timeouts) and gather distinct timed-out step names.
	timeoutsTotal := 0
	timeoutSteps := []string{}
	{
		seen := map[string]bool{}
		for _, st := range eg.Steps {
			r := results[st.Name]
			if r == nil {
				continue
			}
			// Only count timeouts that happened in this live run. Inherited
			// steps contribute nothing (they did not fire a step_timeout event
			// in this run).
			if r.Status == "inherited" {
				continue
			}
			if r.TimedOut {
				if !seen[st.Name] {
					seen[st.Name] = true
					timeoutSteps = append(timeoutSteps, st.Name)
				}
			}
			// Each attempt that timed out was emitted as step_timeout; use
			// len(RetryAttempts)+1 only when TimedOut=true on final attempt.
			// To keep the running counter exact, we track it in a dedicated
			// variable during execution (see liveTimeoutEventCount below).
		}
		sort.Strings(timeoutSteps)
	}
	// Use the live counter tracked during execution if present.
	timeoutsTotal = liveTimeoutEventCount
	// F22 params field.
	paramsOut := map[string]string{}
	for k, v := range opts.params {
		paramsOut[k] = v
	}
	timeoutsSummary := map[string]interface{}{
		"total": timeoutsTotal,
		"steps": timeoutSteps,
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
		"hooks":             hooksReport,
		"step_outputs":      publicStepOutputs,
		"resumed_from":      resumedFromVal,
		"secrets":           secretsReport,
		"artifacts_summary": artifactsSummary,
		"timeouts_summary":  timeoutsSummary,
		"params":            paramsOut,
	}
	b, _ := json.MarshalIndent(report, "", "  ")
	if red != nil {
		b = red.redactBytes(b)
	}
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
	if r.Status == "skipped" || r.Status == "cancelled" || r.Status == "conditionally_skipped" || r.Status == "inherited" {
		entry["attempts"] = 0
		entry["exit_code"] = nil
		entry["duration_ms"] = 0
		entry["started_at"] = nil
		entry["ended_at"] = nil
	}
	if r.Status == "inherited" && r.OriginalStatus != "" {
		entry["original_status"] = r.OriginalStatus
	}
	// cache_key
	if r.Status == "conditionally_skipped" {
		entry["cache_key"] = nil
	} else if r.Cacheable && r.CacheKey != "" {
		entry["cache_key"] = r.CacheKey
	} else {
		entry["cache_key"] = nil
	}
	// retry_attempts (always present)
	ra := r.RetryAttempts
	if ra == nil {
		ra = []int{}
	}
	if r.Status == "conditionally_skipped" || r.Status == "skipped" || r.Status == "cancelled" || r.Status == "cached" || r.Status == "inherited" {
		ra = []int{}
	}
	entry["retry_attempts"] = ra
	if r.Error != "" {
		entry["error"] = r.Error
	}
	// artifacts per-step (always present)
	artOut := []map[string]interface{}{}
	neutral := r.Status == "skipped" || r.Status == "cached" ||
		r.Status == "cancelled" || r.Status == "conditionally_skipped" ||
		r.Status == "inherited"
	if !neutral && len(r.Artifacts) > 0 {
		for _, a := range r.Artifacts {
			m := map[string]interface{}{
				"name":     a.Name,
				"path":     a.Path,
				"required": a.Required,
				"present":  a.Present,
				"size":     a.Size,
			}
			if a.Present {
				m["sha256"] = a.Sha256
			} else {
				m["sha256"] = nil
			}
			artOut = append(artOut, m)
		}
	}
	entry["artifacts"] = artOut
	// F21: timed_out always present. Neutral statuses always report false.
	if neutral {
		entry["timed_out"] = false
	} else {
		entry["timed_out"] = r.TimedOut
	}
	if withName {
		entry["name"] = name
	}
	return entry
}

// ------------------------- when expression -------------------------

var whenIdentRe = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*$`)
var whenIntRe = regexp.MustCompile(`^-?[0-9]+$`)

// evalWhen takes a post-interpolation expression and returns (boolValue, err).
// On syntactic errors returns err; the caller should treat err as exit-4 validation.
func evalWhen(expr string) (bool, error) {
	trim := strings.TrimSpace(expr)
	if trim == "" {
		return false, fmt.Errorf("invalid when expression: %s", expr)
	}
	if strings.Contains(trim, "\x00") {
		return false, fmt.Errorf("invalid when expression: %s", expr)
	}
	// Bare literal
	if trim == "true" {
		return true, nil
	}
	if trim == "false" {
		return false, nil
	}
	// Equality / inequality: find `==` or `!=` or `<=` or `>=` or `<` or `>`
	// We find the operator that splits the string. Order matters: longer ops first.
	ops := []string{"==", "!=", "<=", ">=", "<", ">"}
	for _, op := range ops {
		idx := strings.Index(trim, op)
		if idx < 0 {
			continue
		}
		// Ensure there are no additional instances that would make it ambiguous.
		// For simplicity, use the first occurrence. There must be content on
		// both sides.
		lhs := strings.TrimSpace(trim[:idx])
		rhs := strings.TrimSpace(trim[idx+len(op):])
		if lhs == "" || rhs == "" {
			return false, fmt.Errorf("invalid when expression: %s", expr)
		}
		// Disallow nested ops in rhs (e.g. "a == b == c").
		for _, op2 := range ops {
			if strings.Contains(rhs, op2) {
				return false, fmt.Errorf("invalid when expression: %s", expr)
			}
		}
		switch op {
		case "==", "!=":
			lv, lok := parseWhenStringOperand(lhs)
			rv, rok := parseWhenStringOperand(rhs)
			if !lok || !rok {
				return false, fmt.Errorf("invalid when expression: %s", expr)
			}
			eq := lv == rv
			if op == "==" {
				return eq, nil
			}
			return !eq, nil
		case "<", "<=", ">", ">=":
			if !whenIntRe.MatchString(lhs) || !whenIntRe.MatchString(rhs) {
				return false, fmt.Errorf("invalid when expression: %s", expr)
			}
			li, err := strconv.ParseInt(lhs, 10, 64)
			if err != nil {
				return false, fmt.Errorf("invalid when expression: %s", expr)
			}
			ri, err := strconv.ParseInt(rhs, 10, 64)
			if err != nil {
				return false, fmt.Errorf("invalid when expression: %s", expr)
			}
			switch op {
			case "<":
				return li < ri, nil
			case "<=":
				return li <= ri, nil
			case ">":
				return li > ri, nil
			case ">=":
				return li >= ri, nil
			}
		}
	}
	return false, fmt.Errorf("invalid when expression: %s", expr)
}

// parseWhenStringOperand interprets a single token as either a bare identifier
// (returned as its literal text) or a single-quoted string (without the quotes).
func parseWhenStringOperand(tok string) (string, bool) {
	if len(tok) >= 2 && tok[0] == '\'' && tok[len(tok)-1] == '\'' {
		inner := tok[1 : len(tok)-1]
		if strings.Contains(inner, "'") {
			return "", false
		}
		return inner, true
	}
	if whenIdentRe.MatchString(tok) {
		return tok, true
	}
	return "", false
}

// ------------------------- retry backoff -------------------------

// computeRetryDelay returns the delay in ms before `attempt` (attempt>=2).
// When st.HasRetryBlk is true, use st.Retry; otherwise use fixed 100ms (R1 back-compat).
func computeRetryDelay(st *ExpStep, attempt int) int {
	if attempt < 2 {
		return 0
	}
	n := attempt - 1 // n == 1 before attempt 2, n == 2 before attempt 3, ...
	var delay int
	if !st.HasRetryBlk {
		delay = 100
	} else {
		switch st.Retry.Backoff {
		case "linear":
			delay = st.Retry.InitialMs * n
		case "exponential":
			// delay = initial_ms * 2^(n-1)
			exp := 1
			for i := 0; i < n-1; i++ {
				exp *= 2
			}
			delay = st.Retry.InitialMs * exp
		default:
			delay = st.Retry.InitialMs
		}
		if st.Retry.MaxMs > 0 && delay > st.Retry.MaxMs {
			delay = st.Retry.MaxMs
		}
		if st.Retry.Jitter && delay > 0 {
			span := delay / 4
			if span > 0 {
				sub := mathrand.Intn(span + 1)
				delay -= sub
				if delay < 0 {
					delay = 0
				}
			}
		}
	}
	if delay < 0 {
		delay = 0
	}
	return delay
}

// ------------------------- step execution -------------------------

// cloneStrMap returns a shallow copy of m.
func cloneStrMap(m map[string]string) map[string]string {
	out := map[string]string{}
	for k, v := range m {
		out[k] = v
	}
	return out
}

// resolveForeachItems resolves the items list at runtime. Returns (items, "").
// On error returns (nil, "error_code"). error_code is one of "foreach_undef_env",
// "foreach_bad_ref", "foreach_missing_key".
func resolveForeachItems(src *SrcStep, bst *ExpStep, resolvedEnv map[string]string, stepOutputs map[string]map[string]interface{}, parentEnv map[string]string) ([]string, string) {
	switch src.Foreach.Kind {
	case "literal":
		return append([]string(nil), src.Foreach.LitItems...), ""
	case "env":
		v, ok := resolvedEnv[src.Foreach.EnvVar]
		if !ok {
			if pv, pok := parentEnv[src.Foreach.EnvVar]; pok {
				v = pv
				ok = true
			}
		}
		if !ok {
			if wv, wok := bst.WFEnv[src.Foreach.EnvVar]; wok {
				v = wv
				ok = true
			}
		}
		if !ok {
			return nil, "foreach_undef_env"
		}
		v = strings.TrimSpace(v)
		if v == "" {
			return []string{}, ""
		}
		parts := strings.Split(v, ",")
		out := make([]string, 0, len(parts))
		for _, p := range parts {
			out = append(out, strings.TrimSpace(p))
		}
		return out, ""
	case "stepref":
		base := src.Foreach.RefStep
		key := src.Foreach.RefKey
		outMap, ok := stepOutputs[base]
		if !ok {
			return nil, "foreach_missing_key"
		}
		val, ok := outMap[key]
		if !ok {
			return nil, "foreach_missing_key"
		}
		if arr, ok := val.([]interface{}); ok {
			out := make([]string, 0, len(arr))
			for _, e := range arr {
				if s, ok := e.(string); ok {
					out = append(out, s)
				} else {
					return nil, "foreach_bad_ref"
				}
			}
			return out, ""
		}
		if s, ok := val.(string); ok {
			// Interpret as CSV.
			s = strings.TrimSpace(s)
			if s == "" {
				return []string{}, ""
			}
			parts := strings.Split(s, ",")
			out := make([]string, 0, len(parts))
			for _, p := range parts {
				out = append(out, strings.TrimSpace(p))
			}
			return out, ""
		}
		return nil, "foreach_bad_ref"
	}
	return nil, "foreach_bad_ref"
}

// isValidOutputValue enforces F16: value must be scalar (string/bool/number) or array of strings.
func isValidOutputValue(v interface{}) bool {
	switch x := v.(type) {
	case string, bool, float64, int, int64, json.Number:
		_ = x
		return true
	case []interface{}:
		for _, e := range x {
			if _, ok := e.(string); !ok {
				return false
			}
		}
		return true
	}
	return false
}

func runExpStep(ctx context.Context, st *ExpStep, cmdStr string, pipeStages []string, envMap map[string]string, runDir string, ew *eventWriter, mu *sync.Mutex, runningProcs map[string]*procHandleStub, resourcesActive bool) stepResult {
	red := ew.red
	r := stepResult{Name: st.Name, Status: "failed", Attempts: 0, RetryAttempts: []int{}}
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
		var retryDelayMs int
		if attempt > 1 {
			retryDelayMs = computeRetryDelay(st, attempt)
			if retryDelayMs > 0 {
				select {
				case <-ctx.Done():
					ended := time.Now().UTC()
					r.EndedAt = &ended
					r.DurationMs = ended.Sub(started).Milliseconds()
					ec := finalExit
					r.ExitCode = &ec
					return r
				case <-time.After(time.Duration(retryDelayMs) * time.Millisecond):
				}
			} else {
				select {
				case <-ctx.Done():
					ended := time.Now().UTC()
					r.EndedAt = &ended
					r.DurationMs = ended.Sub(started).Milliseconds()
					ec := finalExit
					r.ExitCode = &ec
					return r
				default:
				}
			}
			r.RetryAttempts = append(r.RetryAttempts, retryDelayMs)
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
		if attempt >= 2 {
			startEv["retry_delay_ms"] = retryDelayMs
		}
		ew.write(startEv)
		atStart := time.Now()

		cmd := exec.Command("bash", "-lc", shellCmd)
		if red != nil && len(red.values) > 0 {
			cmd.Stdout = &redactingWriter{w: stdoutF, r: red}
			cmd.Stderr = &redactingWriter{w: stderrF, r: red}
		} else {
			cmd.Stdout = stdoutF
			cmd.Stderr = stderrF
		}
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
			} else {
				exitCode = 1
			}
		}
		if timedOut {
			if exitCode == 0 {
				exitCode = 143
			}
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
		// F21: emit step_timeout record immediately after step_finished.
		if timedOut {
			bumpTimeoutCount()
			ew.write(map[string]interface{}{
				"ts":         nowTS(),
				"event":      "step_timeout",
				"step":       st.Name,
				"attempt":    attempt,
				"timeout_ms": st.TimeoutMs,
				"elapsed_ms": attemptDur,
			})
		}
		// Track whether this attempt was the one that timed out. r.TimedOut
		// reflects the *last* attempt's timeout state; overwrite each attempt.
		r.TimedOut = timedOut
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
	// F21: if the last attempt was terminated by the timeout path, set Error.
	// The precedence check (missing_output > missing_step_output >
	// missing_artifact > bad_output_json > timeout) happens in the caller when
	// it applies downgrades. Here we set "timeout" if nothing else yet
	// populated Error. The caller should only override r.Error if the higher-
	// precedence downgrade applies.
	if r.TimedOut && r.Error == "" {
		r.Error = "timeout"
	}
	return r
}

type procHandleStub struct {
	pgid int
	proc *os.Process
}

// ------------------------- F20 --dry-run -------------------------

func runDryRun(
	wfPath, absWF, runDir, runID string,
	opts runOpts,
	wf *Workflow,
	eg *ExpandedGraph,
	onlyExp, skipExp map[string]bool,
	parentEnv map[string]string,
	poolCPU, poolMem int,
	red *redactor,
) {
	// Determine included set based on only/skip closures.
	succsOf := map[string][]string{}
	for _, st := range eg.Steps {
		for _, d := range st.Needs {
			succsOf[d] = append(succsOf[d], st.Name)
		}
	}
	predsOf := map[string][]string{}
	for _, st := range eg.Steps {
		predsOf[st.Name] = append([]string(nil), st.Needs...)
	}
	included := map[string]bool{}
	if len(onlyExp) > 0 {
		q := []string{}
		for n := range onlyExp {
			included[n] = true
			q = append(q, n)
		}
		for len(q) > 0 {
			n := q[0]
			q = q[1:]
			for _, p := range predsOf[n] {
				if !included[p] {
					included[p] = true
					q = append(q, p)
				}
			}
		}
	} else {
		for _, st := range eg.Steps {
			included[st.Name] = true
		}
	}
	// Skip closure: remove skipped and everything downstream
	if len(skipExp) > 0 {
		q := []string{}
		for n := range skipExp {
			q = append(q, n)
		}
		removed := map[string]bool{}
		for len(q) > 0 {
			n := q[0]
			q = q[1:]
			if removed[n] {
				continue
			}
			removed[n] = true
			for _, s := range succsOf[n] {
				if !removed[s] {
					q = append(q, s)
				}
			}
		}
		for n := range removed {
			delete(included, n)
		}
	}

	// Build per-step plan entries in eg.Steps order.
	stepList := []map[string]interface{}{}
	for idx, st := range eg.Steps {
		if !included[st.Name] {
			continue
		}
		var cmdVal interface{} = nil
		var pipeVal interface{} = nil
		effEnv := map[string]string{}
		hashEnv := map[string]string{}
		cmdInterp := ""
		pipeInterp := []string{}
		if !st.IsForeachBase {
			c, p, env, hash, err := resolveEffective(&st, runID, parentEnv)
			if err != nil {
				exitf(4, "%s", err.Error())
			}
			effEnv = env
			hashEnv = hash
			cmdInterp = c
			pipeInterp = p
		}
		if st.HasPipe {
			out := make([]interface{}, len(pipeInterp))
			for i, s := range pipeInterp {
				if red != nil {
					s = red.redact(s)
				}
				out[i] = s
			}
			pipeVal = out
			cmdVal = nil
		} else if st.IsForeachBase {
			cmdVal = st.Cmd
			pipeVal = nil
		} else {
			s := cmdInterp
			if red != nil {
				s = red.redact(s)
			}
			cmdVal = s
			pipeVal = nil
		}
		// when
		var whenRaw interface{} = nil
		var whenResult interface{} = nil
		if st.HasWhen {
			whenRaw = st.When
			// Interpolate the when expression using resolved env for evaluation.
			builtins := map[string]string{
				"FLOWR_STEP":   st.Name,
				"FLOWR_RUN_ID": runID,
			}
			for k, v := range st.MatrixVals {
				builtins["FLOWR_MATRIX_"+k] = v
			}
			interpWhen, err := interpolate(st.When, []func(string) (string, bool){
				func(n string) (string, bool) { v, ok := effEnv[n]; return v, ok },
				paramsResolver,
				func(n string) (string, bool) { v, ok := wf.Env[n]; return v, ok },
				func(n string) (string, bool) { v, ok := parentEnv[n]; return v, ok },
				func(n string) (string, bool) { v, ok := builtins[n]; return v, ok },
			})
			if err != nil {
				exitf(4, "%s", err.Error())
			}
			if !strings.Contains(interpWhen, "${step.") {
				b, e := evalWhen(interpWhen)
				if e != nil {
					exitf(4, "%s", e.Error())
				}
				whenResult = b
			}
		}
		// retry_policy (normalised)
		rp := map[string]interface{}{
			"count":      0,
			"backoff":    "fixed",
			"initial_ms": 100,
			"max_ms":     0,
			"jitter":     false,
		}
		if st.HasRetryBlk {
			rp["count"] = st.Retry.Count
			rp["backoff"] = st.Retry.Backoff
			rp["initial_ms"] = st.Retry.InitialMs
			rp["max_ms"] = st.Retry.MaxMs
			rp["jitter"] = st.Retry.Jitter
		} else if st.Retries > 0 {
			rp["count"] = st.Retries
		}
		// cacheable & cache_key
		cacheable := len(st.Inputs) > 0 || len(st.Outputs) > 0
		var cacheKey interface{} = nil
		cacheHitProjected := false
		if cacheable && !st.IsForeachBase {
			hasDeferred := strings.Contains(cmdInterp, "${step.")
			for _, v := range hashEnv {
				if strings.Contains(v, "${step.") {
					hasDeferred = true
					break
				}
			}
			var keyStr string
			var err error
			keyStr, _, err = computeCacheKey(cmdInterp, hashEnv, st.MatrixVals, st.Inputs, st.Outputs)
			if err == nil {
				cacheKey = keyStr
				if !opts.noCache && !hasDeferred {
					if ce, ok := readCache(keyStr); ok && cacheValidates(ce) {
						cacheHitProjected = true
					}
				}
			}
		}
		// needs sorted
		ns := append([]string(nil), st.Needs...)
		sort.Strings(ns)
		if ns == nil {
			ns = []string{}
		}
		// artifacts (declared list)
		artList := []map[string]interface{}{}
		for _, a := range st.Artifacts {
			artList = append(artList, map[string]interface{}{
				"name":     a.Name,
				"path":     a.Path,
				"required": a.Required,
			})
		}
		_ = idx
		entry := map[string]interface{}{
			"name":                st.Name,
			"cmd":                 cmdVal,
			"pipe":                pipeVal,
			"needs":               ns,
			"uses":                map[string]int{"cpu": st.UsesCPU, "memory_mb": st.UsesMem},
			"cacheable":           cacheable,
			"cache_key":           cacheKey,
			"cache_hit_projected": cacheHitProjected,
			"when":                whenRaw,
			"when_result":         whenResult,
			"retry_policy":        rp,
			"artifacts":           artList,
			"timeout_ms":          st.TimeoutMs,
		}
		stepList = append(stepList, entry)
	}

	// layers (filtered by inclusion).
	aRes := analyze(eg)
	layers := [][]string{}
	for _, layer := range aRes.order {
		filtered := []string{}
		for _, n := range layer {
			if included[n] {
				filtered = append(filtered, n)
			}
		}
		if len(filtered) > 0 {
			sort.Strings(filtered)
			layers = append(layers, filtered)
		}
	}

	hookEntry := func(has bool, cmd string) map[string]interface{} {
		if !has {
			return map[string]interface{}{"declared": false, "cmd": nil}
		}
		// Interpolate hook cmd using workflow env + parent env + builtins.
		builtins := map[string]string{
			"FLOWR_RUN_ID":   runID,
			"FLOWR_WORKFLOW": absWF,
		}
		out, err := interpolate(cmd, []func(string) (string, bool){
			paramsResolver,
			func(n string) (string, bool) { v, ok := wf.Env[n]; return v, ok },
			func(n string) (string, bool) { v, ok := parentEnv[n]; return v, ok },
			func(n string) (string, bool) { v, ok := builtins[n]; return v, ok },
		})
		if err != nil {
			exitf(4, "%s", err.Error())
		}
		if red != nil {
			out = red.redact(out)
		}
		return map[string]interface{}{"declared": true, "cmd": out}
	}
	hooks := map[string]interface{}{
		"on_start":   hookEntry(wf.Hooks.HasOnStart, wf.Hooks.OnStartCmd),
		"on_success": hookEntry(wf.Hooks.HasOnSuccess, wf.Hooks.OnSuccessCmd),
		"on_failure": hookEntry(wf.Hooks.HasOnFailure, wf.Hooks.OnFailureCmd),
	}

	declaredSecrets := append([]string(nil), wf.SecretKeys...)
	sort.Strings(declaredSecrets)
	if declaredSecrets == nil {
		declaredSecrets = []string{}
	}

	planParams := map[string]string{}
	for k, v := range opts.params {
		planParams[k] = v
	}
	plan := map[string]interface{}{
		"run_id":        runID,
		"workflow_file": absWF,
		"max_parallel":  opts.maxPar,
		"resources": map[string]int{
			"cpu":       poolCPU,
			"memory_mb": poolMem,
		},
		"steps":   stepList,
		"layers":  layers,
		"hooks":   hooks,
		"secrets": map[string]interface{}{"declared": declaredSecrets},
		"params":  planParams,
	}

	b, _ := json.MarshalIndent(plan, "", "  ")
	b = append(b, '\n')
	if red != nil {
		b = red.redactBytes(b)
	}
	// Write plan.json into run dir (verbatim of what we print to stdout).
	if err := os.WriteFile(filepath.Join(runDir, "plan.json"), b, 0o644); err != nil {
		exitf(1, "cannot write plan.json: %v", err)
	}
	// Print to stdout.
	os.Stdout.Write(b)
	os.Exit(0)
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

// ------------------------- F23 flowr graph -------------------------

func cmdGraph(args []string) {
	// Parse args: positional workflow, repeatable --only-step/--skip-step/--param.
	// Reject --no-cache, --max-parallel, --slots, --resume, --dry-run.
	var wfPath string
	var onlyStep []string
	var skipStep []string
	params := map[string]string{}
	var paramOrder []string
	i := 0
	for i < len(args) {
		a := args[i]
		switch {
		case a == "--only-step":
			if i+1 >= len(args) {
				exitf(4, "--only-step needs a value")
			}
			lst, err := parseList(args[i+1])
			if err != nil {
				exitf(4, "invalid --only-step: %v", err)
			}
			onlyStep = append(onlyStep, lst...)
			i += 2
		case a == "--skip-step":
			if i+1 >= len(args) {
				exitf(4, "--skip-step needs a value")
			}
			lst, err := parseList(args[i+1])
			if err != nil {
				exitf(4, "invalid --skip-step: %v", err)
			}
			skipStep = append(skipStep, lst...)
			i += 2
		case a == "--param":
			if i+1 >= len(args) {
				exitf(4, "--param needs a value")
			}
			raw := args[i+1]
			eq := strings.IndexByte(raw, '=')
			if eq <= 0 {
				exitf(4, "invalid --param: %s", raw)
			}
			k := raw[:eq]
			v := raw[eq+1:]
			if !identRe.MatchString(k) {
				exitf(4, "invalid --param: %s", raw)
			}
			if strings.Contains(v, "\x00") {
				exitf(4, "--param value contains NUL: %s", k)
			}
			if _, dup := params[k]; dup {
				exitf(4, "duplicate --param key: %s", k)
			}
			if isBuiltinParamName(k) {
				exitf(4, "--param shadows builtin: %s", k)
			}
			params[k] = v
			paramOrder = append(paramOrder, k)
			i += 2
		case a == "--no-cache" || a == "--max-parallel" || a == "--slots" ||
			a == "--resume" || a == "--dry-run":
			exitf(4, "unsupported flag for graph: %s", a)
		case strings.HasPrefix(a, "--"):
			exitf(4, "unsupported flag for graph: %s", a)
		default:
			if wfPath != "" {
				exitf(4, "multiple workflow files")
			}
			wfPath = a
			i++
		}
	}
	if wfPath == "" {
		exitf(5, "cannot read workflow: ")
	}
	if _, err := os.Stat(wfPath); err != nil {
		exitf(5, "cannot read workflow: %s", wfPath)
	}

	wf := parseWorkflow(wfPath)

	// Secrets: declare but do not require values unless used.
	sr := &secretResolverT{known: map[string]bool{}, values: map[string]string{}}
	for _, k := range wf.SecretKeys {
		sr.known[k] = true
	}
	globalSecretResolver = sr

	// Validate param shadow of secrets.
	for _, k := range paramOrder {
		if sr.known[k] {
			exitf(4, "--param shadows declared secret: %s", k)
		}
	}
	globalParams = params

	validateStepOutputRefs(wf)
	eg := expand(wf)
	a := analyze(eg)
	if len(a.issues) > 0 {
		// Unknown dependency references: exit 3.
		exitf(3, "unknown needs references present")
	}
	if len(a.cycles) > 0 {
		exitf(2, "workflow contains a cycle")
	}

	// F23: statically expand literal-foreach bases into "base[idx=N]" cells.
	// Unresolved foreach (stepref, envref that can't be resolved here) remain as base nodes.
	{
		srcByName := map[string]*SrcStep{}
		for i := range wf.Steps {
			srcByName[wf.Steps[i].Name] = &wf.Steps[i]
		}
		wfEnv := wf.Env
		newSteps := make([]ExpStep, 0, len(eg.Steps))
		replaced := map[string][]string{}
		for _, st := range eg.Steps {
			if !st.IsForeachBase {
				newSteps = append(newSteps, st)
				continue
			}
			src := srcByName[st.BaseName]
			if src == nil {
				newSteps = append(newSteps, st)
				continue
			}
			var items []string
			switch src.Foreach.Kind {
			case "literal":
				items = append(items, src.Foreach.LitItems...)
			case "env":
				if v, ok := st.StepEnv[src.Foreach.EnvVar]; ok {
					items = strings.Split(v, ",")
				} else if v, ok := wfEnv[src.Foreach.EnvVar]; ok {
					items = strings.Split(v, ",")
				} else if v, ok := os.LookupEnv(src.Foreach.EnvVar); ok {
					items = strings.Split(v, ",")
				} else {
					// Unresolvable at graph time.
					newSteps = append(newSteps, st)
					continue
				}
				cleaned := items[:0]
				for _, it := range items {
					it = strings.TrimSpace(it)
					if it != "" {
						cleaned = append(cleaned, it)
					}
				}
				items = cleaned
			default:
				// stepref or unknown: keep as unresolved base.
				newSteps = append(newSteps, st)
				continue
			}
			if len(items) == 0 {
				newSteps = append(newSteps, st)
				continue
			}
			cellNames := make([]string, 0, len(items))
			for ci, it := range items {
				cellNm := fmt.Sprintf("%s[idx=%d]", st.BaseName, ci)
				cell := st
				cell.Name = cellNm
				cell.IsForeachBase = false
				cell.IsForeachCell = true
				cell.ForeachIdx = ci
				cell.ForeachItem = it
				newSteps = append(newSteps, cell)
				cellNames = append(cellNames, cellNm)
			}
			replaced[st.BaseName] = cellNames
		}
		if len(replaced) > 0 {
			// Rewrite any Needs entries that point at a replaced base to point at all its cells.
			for i := range newSteps {
				if len(newSteps[i].Needs) == 0 {
					continue
				}
				rebuilt := []string{}
				seen := map[string]bool{}
				for _, d := range newSteps[i].Needs {
					if cells, ok := replaced[d]; ok {
						for _, c := range cells {
							if !seen[c] {
								seen[c] = true
								rebuilt = append(rebuilt, c)
							}
						}
					} else {
						if !seen[d] {
							seen[d] = true
							rebuilt = append(rebuilt, d)
						}
					}
				}
				newSteps[i].Needs = rebuilt
			}
			eg.Steps = newSteps
			// Rebuild NameToIdx and BaseToExp bookkeeping for downstream closure logic.
			eg.NameToIdx = map[string]int{}
			for i := range eg.Steps {
				eg.NameToIdx[eg.Steps[i].Name] = i
			}
			for base, cells := range replaced {
				eg.BaseToExp[base] = append([]string(nil), cells...)
				eg.IsBase[base] = true
			}
		}
	}

	// Determine only/skip closures (same semantics as run).
	nameSet := map[string]bool{}
	for _, st := range eg.Steps {
		nameSet[st.Name] = true
	}
	// Also accept base names (for foreach unresolved bases).
	baseNames := map[string]bool{}
	for _, st := range eg.Steps {
		if st.IsForeachBase {
			baseNames[st.Name] = true
		}
	}
	// Map user-provided only/skip names → expanded names.
	mapUserName := func(n string) []string {
		if nameSet[n] {
			return []string{n}
		}
		// Match base prefix e.g. "build" → "build[os=linux]" etc.
		out := []string{}
		for _, s := range eg.Steps {
			if s.Name == n {
				out = append(out, s.Name)
				continue
			}
			if strings.HasPrefix(s.Name, n+"[") {
				out = append(out, s.Name)
			}
		}
		return out
	}
	onlyExp := map[string]bool{}
	for _, n := range onlyStep {
		m := mapUserName(n)
		if len(m) == 0 {
			exitf(3, "unknown step in --only-step: %s", n)
		}
		for _, x := range m {
			onlyExp[x] = true
		}
	}
	skipExp := map[string]bool{}
	for _, n := range skipStep {
		m := mapUserName(n)
		if len(m) == 0 {
			exitf(3, "unknown step in --skip-step: %s", n)
		}
		for _, x := range m {
			skipExp[x] = true
		}
	}
	preds := map[string][]string{}
	succs := map[string][]string{}
	for _, st := range eg.Steps {
		preds[st.Name] = append([]string(nil), st.Needs...)
		for _, d := range st.Needs {
			succs[d] = append(succs[d], st.Name)
		}
	}
	included := map[string]bool{}
	if len(onlyExp) > 0 {
		q := []string{}
		for n := range onlyExp {
			included[n] = true
			q = append(q, n)
		}
		for len(q) > 0 {
			n := q[0]
			q = q[1:]
			for _, p := range preds[n] {
				if !included[p] {
					included[p] = true
					q = append(q, p)
				}
			}
		}
	} else {
		for _, st := range eg.Steps {
			included[st.Name] = true
		}
	}
	if len(skipExp) > 0 {
		q := []string{}
		for n := range skipExp {
			q = append(q, n)
		}
		removed := map[string]bool{}
		for len(q) > 0 {
			n := q[0]
			q = q[1:]
			if removed[n] {
				continue
			}
			removed[n] = true
			delete(included, n)
			for _, s := range succs[n] {
				if !removed[s] {
					q = append(q, s)
				}
			}
		}
	}

	// Build parent env for "when" interpolation attempts.
	parentEnv := map[string]string{}
	for _, e := range os.Environ() {
		p := strings.SplitN(e, "=", 2)
		if len(p) == 2 {
			parentEnv[p[0]] = p[1]
		}
	}

	// Classify each included node: unresolved foreach base?, dashed?
	type nodeInfo struct {
		name              string
		unresolvedForeach bool
		dashedWhen        bool
	}
	nodes := []nodeInfo{}
	for _, st := range eg.Steps {
		if !included[st.Name] {
			continue
		}
		ni := nodeInfo{name: st.Name}
		if st.IsForeachBase {
			ni.unresolvedForeach = true
		}
		// Statically evaluate when: if possible.
		if st.HasWhen {
			builtins := map[string]string{
				"FLOWR_STEP":   st.Name,
				"FLOWR_RUN_ID": "graph",
			}
			for k, v := range st.MatrixVals {
				builtins["FLOWR_MATRIX_"+k] = v
			}
			if st.IsForeachCell {
				builtins["FLOWR_FOREACH_IDX"] = strconv.Itoa(st.ForeachIdx)
				builtins["FLOWR_FOREACH_ITEM"] = st.ForeachItem
			}
			interp, err := interpolate(st.When, []func(string) (string, bool){
				paramsResolver,
				func(n string) (string, bool) { v, ok := st.WFEnv[n]; return v, ok },
				func(n string) (string, bool) { v, ok := parentEnv[n]; return v, ok },
				func(n string) (string, bool) { v, ok := builtins[n]; return v, ok },
			})
			if err == nil && !strings.Contains(interp, "${step.") {
				if b, e := evalWhen(interp); e == nil && !b {
					ni.dashedWhen = true
				}
			}
		}
		nodes = append(nodes, ni)
	}
	// Sort nodes by lex name.
	sort.Slice(nodes, func(i, j int) bool { return nodes[i].name < nodes[j].name })

	// Build edges: for each included node st, draw edge from each need d.
	type edge struct {
		from, to string
		dashed   bool
	}
	edges := []edge{}
	for _, st := range eg.Steps {
		if !included[st.Name] {
			continue
		}
		for _, d := range st.Needs {
			if !included[d] {
				continue
			}
			// dashed iff the producer is an unresolved foreach base.
			dashed := false
			for _, pst := range eg.Steps {
				if pst.Name == d && pst.IsForeachBase {
					dashed = true
					break
				}
			}
			edges = append(edges, edge{from: d, to: st.Name, dashed: dashed})
		}
	}
	sort.Slice(edges, func(i, j int) bool {
		if edges[i].from != edges[j].from {
			return edges[i].from < edges[j].from
		}
		return edges[i].to < edges[j].to
	})

	var sb strings.Builder
	sb.WriteString("digraph flowr {\n")
	sb.WriteString("  rankdir=\"LR\";\n")
	sb.WriteString("  node [shape=\"box\"];\n")
	for _, n := range nodes {
		attrs := []string{}
		attrs = append(attrs, "label=\""+n.name+"\"")
		if n.unresolvedForeach {
			attrs = append(attrs, "shape=\"box3d\"")
		}
		if n.dashedWhen {
			attrs = append(attrs, "style=\"dashed\"")
		}
		sb.WriteString("  \"")
		sb.WriteString(n.name)
		sb.WriteString("\" [")
		sb.WriteString(strings.Join(attrs, ","))
		sb.WriteString("];\n")
	}
	for _, e := range edges {
		sb.WriteString("  \"")
		sb.WriteString(e.from)
		sb.WriteString("\" -> \"")
		sb.WriteString(e.to)
		sb.WriteString("\"")
		if e.dashed {
			sb.WriteString(" [style=\"dashed\"]")
		}
		sb.WriteString(";\n")
	}
	sb.WriteString("}\n")
	os.Stdout.Write([]byte(sb.String()))
	os.Exit(0)
}

// ------------------------- main -------------------------

func main() {
	if len(os.Args) < 2 {
		exitf(4, "usage: flowr <run|inspect|replay|cache|graph> ...")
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
	case "graph":
		cmdGraph(os.Args[2:])
	default:
		exitf(4, "unknown subcommand: %s", os.Args[1])
	}
}
GO_EOF

cd /app
go build -o /usr/local/bin/flowr ./cmd/flowr
echo "flowr built at /usr/local/bin/flowr"
