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

// C3: run-id validator. Regex widened to include '.' plus additional edge rules
// enforced by validateRunID.
var runIDRe = regexp.MustCompile(`^[A-Za-z0-9_.\-]+$`)

// F27: tag string validator.
var tagRe = regexp.MustCompile(`^[A-Za-z0-9_][A-Za-z0-9_.\-]*$`)

// C3: validateRunID applies the R7 run-id rules. Returns true iff the raw value
// is acceptable. The empty string, literal "." or "..", leading/trailing ".",
// consecutive ".." anywhere, and any character outside the regex → invalid.
func validateRunID(raw string) bool {
	if raw == "" {
		return false
	}
	if raw == "." || raw == ".." {
		return false
	}
	if raw[0] == '.' || raw[len(raw)-1] == '.' {
		return false
	}
	if strings.Contains(raw, "..") {
		return false
	}
	return runIDRe.MatchString(raw)
}

func dedupStrings(s []string) []string {
	if len(s) == 0 {
		return s
	}
	out := make([]string, 0, len(s))
	seen := map[string]bool{}
	for _, v := range s {
		if !seen[v] {
			seen[v] = true
			out = append(out, v)
		}
	}
	return out
}

var allowedTopKeys = map[string]struct{}{
	"version": {}, "env": {}, "steps": {}, "resources": {}, "hooks": {},
	"secrets": {}, "locks": {}, "budget": {},
}
var allowedStepKeys = map[string]struct{}{
	"name": {}, "cmd": {}, "pipe": {}, "needs": {}, "env": {},
	"retries": {}, "timeout_ms": {}, "on_failure": {},
	"matrix": {}, "inputs": {}, "outputs": {}, "uses": {},
	"retry": {}, "when": {}, "foreach": {}, "artifacts": {},
	"lock": {}, "locks": {}, "tags": {},
}
var allowedBudgetKeys = map[string]struct{}{
	"wall_ms": {}, "max_retries": {},
}
var allowedLockSpecKeys = map[string]struct{}{
	"mode": {}, "capacity": {},
}
var allowedLockRefKeys = map[string]struct{}{
	"name": {}, "mode": {},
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

// F24: lock declaration (workflow top-level)
type LockDecl struct {
	Name     string
	Mode     string // "exclusive" | "shared"
	Capacity int    // for shared only; 1 for exclusive
}

// F24: per-step lock request
type LockReq struct {
	Name string
	Mode string // "exclusive" | "shared"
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
	// F24: lock declarations on this step.
	HasLockField  bool
	HasLocksField bool
	LockName      string    // when HasLockField
	Locks         []LockReq // when HasLocksField (list form)
	// F27: declared tags (sorted, deduplicated).
	Tags []string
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
	// F24: top-level declared locks
	Locks     []LockDecl
	LockByName map[string]*LockDecl
	// F28: run-level budget block. HasBudget indicates the top-level `budget:`
	// mapping was present in YAML. Even when absent, BudgetWallMs/BudgetMaxRetries
	// default to 0 ("unbounded") and surface in the report's neutral values.
	HasBudget        bool
	BudgetWallMs     int
	BudgetMaxRetries int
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

	// F24: parse top-level locks: block (before steps so step refs can validate).
	wf.LockByName = map[string]*LockDecl{}
	if n := findChild(doc, "locks"); n != nil {
		if n.Kind != yaml.MappingNode {
			exitf(4, "locks must be a mapping")
		}
		seenLk := map[string]bool{}
		for i := 0; i < len(n.Content); i += 2 {
			lkName := n.Content[i].Value
			if !identRe.MatchString(lkName) {
				exitf(4, "invalid lock name: %s", lkName)
			}
			if seenLk[lkName] {
				exitf(4, "duplicate lock: %s", lkName)
			}
			seenLk[lkName] = true
			specN := n.Content[i+1]
			if specN.Kind != yaml.MappingNode {
				exitf(4, "lock %s: spec must be a mapping", lkName)
			}
			for _, k := range mapKeys(specN) {
				if _, ok := allowedLockSpecKeys[k]; !ok {
					exitf(4, "unknown lock spec key: %s", k)
				}
			}
			mode := ""
			if mn := findChild(specN, "mode"); mn != nil {
				v, ok := scalarToString(mn)
				if !ok {
					exitf(4, "invalid lock mode: %v", mn.Value)
				}
				if v != "exclusive" && v != "shared" {
					exitf(4, "invalid lock mode: %s", v)
				}
				mode = v
			} else {
				exitf(4, "lock %s: mode is required", lkName)
			}
			cap := 1
			hasCap := false
			if cn := findChild(specN, "capacity"); cn != nil {
				hasCap = true
				var v int
				if err := cn.Decode(&v); err != nil {
					exitf(4, "lock %s: capacity must be integer", lkName)
				}
				if v < 1 {
					exitf(4, "lock %s: capacity must be >= 1", lkName)
				}
				cap = v
			}
			if mode == "exclusive" && hasCap {
				exitf(4, "capacity not permitted on exclusive lock: %s", lkName)
			}
			if mode == "exclusive" {
				cap = 1
			}
			decl := LockDecl{Name: lkName, Mode: mode, Capacity: cap}
			wf.Locks = append(wf.Locks, decl)
		}
		// store by name
		for i := range wf.Locks {
			wf.LockByName[wf.Locks[i].Name] = &wf.Locks[i]
		}
	}

	// F28: parse top-level budget: block.
	if n := findChild(doc, "budget"); n != nil {
		if n.Kind != yaml.MappingNode {
			exitf(4, "budget must be a mapping")
		}
		wf.HasBudget = true
		for i := 0; i < len(n.Content); i += 2 {
			k := n.Content[i].Value
			if _, ok := allowedBudgetKeys[k]; !ok {
				exitf(4, "unknown budget key: %s", k)
			}
			vn := n.Content[i+1]
			switch k {
			case "wall_ms":
				var v int
				if err := vn.Decode(&v); err != nil {
					exitf(4, "invalid budget.wall_ms: %s", vn.Value)
				}
				if v < 0 {
					exitf(4, "invalid budget.wall_ms: %d", v)
				}
				wf.BudgetWallMs = v
			case "max_retries":
				var v int
				if err := vn.Decode(&v); err != nil {
					exitf(4, "invalid budget.max_retries: %s", vn.Value)
				}
				if v < 0 {
					exitf(4, "invalid budget.max_retries: %d", v)
				}
				wf.BudgetMaxRetries = v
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
				// F28: the key "budget" is per-run-only, never per-step.
				if k == "budget" {
					exitf(4, "unknown step key: budget")
				}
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

		// F24: per-step lock / locks parsing.
		lockN := findChild(sn, "lock")
		locksN := findChild(sn, "locks")
		if lockN != nil && locksN != nil {
			exitf(4, "lock and locks are mutually exclusive on step: %s", st.Name)
		}
		if lockN != nil {
			v, ok := scalarToString(lockN)
			if !ok || v == "" {
				exitf(4, "step %s: lock must be a non-empty string", st.Name)
			}
			if !identRe.MatchString(v) {
				exitf(4, "step %s: invalid lock reference: %s", st.Name, v)
			}
			if _, ok := wf.LockByName[v]; !ok {
				exitf(4, "unknown lock reference: %s", v)
			}
			st.HasLockField = true
			st.LockName = v
		}
		if locksN != nil {
			if locksN.Kind != yaml.SequenceNode {
				exitf(4, "step %s: locks must be a list", st.Name)
			}
			if len(locksN.Content) == 0 {
				exitf(4, "step %s: locks list must be non-empty", st.Name)
			}
			seenL := map[string]bool{}
			for _, lm := range locksN.Content {
				if lm.Kind != yaml.MappingNode {
					exitf(4, "step %s: locks entries must be mappings", st.Name)
				}
				for _, k := range mapKeys(lm) {
					if _, ok := allowedLockRefKeys[k]; !ok {
						exitf(4, "step %s: unknown locks entry key: %s", st.Name, k)
					}
				}
				nName := findChild(lm, "name")
				nMode := findChild(lm, "mode")
				if nName == nil {
					exitf(4, "step %s: locks entry missing name", st.Name)
				}
				if nMode == nil {
					exitf(4, "step %s: locks entry missing mode", st.Name)
				}
				nv, ok := scalarToString(nName)
				if !ok || nv == "" {
					exitf(4, "step %s: locks entry name must be non-empty string", st.Name)
				}
				mv, ok := scalarToString(nMode)
				if !ok {
					exitf(4, "step %s: locks entry mode must be string", st.Name)
				}
				if mv != "exclusive" && mv != "shared" {
					exitf(4, "invalid lock mode: %s", mv)
				}
				decl, found := wf.LockByName[nv]
				if !found {
					exitf(4, "unknown lock reference: %s", nv)
				}
				if mv == "shared" && decl.Mode == "exclusive" {
					exitf(4, "cannot request shared mode on exclusive lock: %s", nv)
				}
				if seenL[nv] {
					exitf(4, "duplicate lock on step: %s", nv)
				}
				seenL[nv] = true
				st.Locks = append(st.Locks, LockReq{Name: nv, Mode: mv})
			}
			st.HasLocksField = true
		}

		// F27: parse tags:
		if tn := findChild(sn, "tags"); tn != nil {
			if tn.Kind != yaml.SequenceNode {
				exitf(4, "tags must be a list of strings on step: %s", st.Name)
			}
			seenTag := map[string]bool{}
			collected := []string{}
			for _, c := range tn.Content {
				tv, tok := scalarToString(c)
				if !tok {
					exitf(4, "tags must be a list of strings on step: %s", st.Name)
				}
				if tv == "" || !tagRe.MatchString(tv) {
					exitf(4, "invalid tag: %s", tv)
				}
				if seenTag[tv] {
					exitf(4, "duplicate tag on step %s: %s", st.Name, tv)
				}
				seenTag[tv] = true
				collected = append(collected, tv)
			}
			sort.Strings(collected)
			st.Tags = collected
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
	// F24: resolved lock request set (sorted by name asc) for this expanded cell.
	LockReqs []LockReq
	// F27: tags inherited from the base step (sorted, deduplicated).
	Tags []string
}

type ExpandedGraph struct {
	Steps     []ExpStep
	NameToIdx map[string]int
	BaseToExp map[string][]string
	IsBase    map[string]bool
	WFEnv     map[string]string
}

// F24: buildLockReqs returns the step's lock request set, sorted by name asc.
func buildLockReqs(st *SrcStep) []LockReq {
	var out []LockReq
	if st.HasLockField {
		out = append(out, LockReq{Name: st.LockName, Mode: "exclusive"})
	} else if st.HasLocksField {
		out = append(out, st.Locks...)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Name < out[j].Name })
	return out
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
				LockReqs:    buildLockReqs(&st),
				Tags:        append([]string(nil), st.Tags...),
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
				LockReqs:    buildLockReqs(&st),
				Tags:        append([]string(nil), st.Tags...),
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
	}
	cacheOut := map[string]string{}
	for _, k := range wfKeys {
		if k == "FLOWR_RUN_ID" {
			continue
		}
		cacheOut[k] = out[k]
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
	if len(path) > 1 && cur == start {
		return append([]string(nil), path[:len(path)-1]...), true
	}
	nexts := append([]string(nil), needs[cur]...)
	sort.Strings(nexts)
	for _, nxt := range nexts {
		if !inScc[nxt] {
			continue
		}
		if nxt == start && len(path) >= 2 {
			return append(append([]string(nil), path...), start), true
		}
		if used[nxt] {
			continue
		}
		used[nxt] = true
		res, ok := findCyclePath(start, nxt, inScc, needs, used, append(path, nxt))
		if ok {
			return res, true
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
	}
	for _, st := range eg.Steps {
		for _, d := range st.Needs {
			if _, ok := eg.NameToIdx[d]; !ok {
				continue
			}
			indeg[st.Name]++
			succ[d] = append(succ[d], st.Name)
			needs[st.Name] = append(needs[st.Name], d)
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
			used := map[string]bool{start: true}
			path, ok := findCyclePath(start, start, inScc, needs, used, []string{start})
			if ok {
				if len(path) > 0 && path[len(path)-1] == start {
					path = path[:len(path)-1]
				}
				a.cycles = append(a.cycles, path)
			} else {
				a.cycles = append(a.cycles, []string{start})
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
	// F24: per-step lock fields.
	LocksRequested []LockReq
	LocksWaitMs    int64
	// F27: declared tags for reporting (always present; empty list when undeclared).
	Tags []string
}

// ---------------- Secret redactor ----------------

type redactor struct {
	values []string // sorted longest-first
	count  int64
	mu     sync.Mutex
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
	d, ok := tok.(json.Delim)
	if !ok || d != '{' {
		return nil, fmt.Errorf("output.json must be an object")
	}
	out := map[string]interface{}{}
	for dec.More() {
		tok, err := dec.Token()
		if err != nil {
			return nil, err
		}
		key, ok := tok.(string)
		if !ok {
			return nil, fmt.Errorf("output.json key must be string")
		}
		if _, dup := out[key]; dup {
			return nil, fmt.Errorf("duplicate key: %s", key)
		}
		var v interface{}
		if err := dec.Decode(&v); err != nil {
			return nil, err
		}
		if !identRe.MatchString(key) {
			return nil, fmt.Errorf("invalid key: %s", key)
		}
		if !isValidOutputValue(v) {
			return nil, fmt.Errorf("invalid value for key: %s", key)
		}
		out[key] = v
	}
	tok, err = dec.Token()
	if err != nil {
		return nil, err
	}
	d, ok = tok.(json.Delim)
	if !ok || d != '}' {
		return nil, fmt.Errorf("output.json must end with object")
	}
	if dec.More() {
		return nil, fmt.Errorf("extra data after output.json object")
	}
	if tok, err := dec.Token(); err != io.EOF {
		if err != nil {
			return nil, err
		}
		return nil, fmt.Errorf("extra data after output.json object")
	} else {
		_ = tok
	}
	return out, nil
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
	// F27: repeatable --tag selections (order-of-appearance preserved; dedup is
	// an error at CLI parse time). Empty → no tag filtering.
	tags    []string
	tagsSet map[string]bool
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
			raw := args[i+1]
			// C3: validate run-id using R7 regex + edge-rule checks.
			if !validateRunID(raw) {
				exitf(4, "invalid --run-id: %s", raw)
			}
			opts.runID = raw
			i += 2
		case a == "--tag":
			if i+1 >= len(args) {
				exitf(4, "--tag needs a value")
			}
			raw := args[i+1]
			if raw == "" {
				exitf(4, "invalid --tag: %s", raw)
			}
			if !tagRe.MatchString(raw) {
				exitf(4, "invalid --tag: %s", raw)
			}
			if opts.tagsSet == nil {
				opts.tagsSet = map[string]bool{}
			}
			if opts.tagsSet[raw] {
				exitf(4, "duplicate --tag: %s", raw)
			}
			opts.tagsSet[raw] = true
			opts.tags = append(opts.tags, raw)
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
			raw := args[i+1]
			// C3: prior run-id must satisfy the same validator (the R7 regex +
			// edge-rule checks). A malformed prior id is rejected before we
			// stat the directory.
			if !validateRunID(raw) {
				exitf(4, "invalid --run-id: %s", raw)
			}
			opts.resume = raw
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

// ------------------------- F24 lock manager -------------------------

// lockHold captures one active holding of a lock.
type lockHold struct {
	mode   string // "exclusive" | "shared"
	holder string // expanded step name
}

type lockManager struct {
	mu       sync.Mutex
	decls    map[string]*LockDecl
	// name -> list of current holders. If any holder has mode==exclusive
	// there can be only one. For shared, len may be up to capacity.
	held     map[string][]lockHold
	acqCount int64
}

func newLockManager(wf *Workflow) *lockManager {
	m := &lockManager{
		decls: map[string]*LockDecl{},
		held:  map[string][]lockHold{},
	}
	for i := range wf.Locks {
		m.decls[wf.Locks[i].Name] = &wf.Locks[i]
	}
	return m
}

// canAcquireLocked returns true iff the full set `reqs` can be acquired now.
// Must be called with m.mu held.
func (m *lockManager) canAcquireLocked(reqs []LockReq) bool {
	for _, r := range reqs {
		decl := m.decls[r.Name]
		holders := m.held[r.Name]
		if len(holders) == 0 {
			continue
		}
		// any exclusive holder blocks.
		for _, h := range holders {
			if h.mode == "exclusive" {
				return false
			}
		}
		// Requesting exclusive conflicts with any shared holders.
		if r.Mode == "exclusive" {
			if len(holders) > 0 {
				return false
			}
		} else {
			// shared: ensure holders+1 <= capacity.
			cap := 1
			if decl != nil {
				cap = decl.Capacity
				if cap < 1 {
					cap = 1
				}
			}
			if len(holders)+1 > cap {
				return false
			}
		}
	}
	return true
}

// tryAcquireAll attempts to acquire the entire request set atomically.
// Returns true on success. On failure makes no change. Safe to call concurrently.
func (m *lockManager) tryAcquireAll(holder string, reqs []LockReq) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	if !m.canAcquireLocked(reqs) {
		return false
	}
	for _, r := range reqs {
		m.held[r.Name] = append(m.held[r.Name], lockHold{mode: r.Mode, holder: holder})
	}
	m.acqCount++
	return true
}

// releaseAll releases all locks held by holder for the given request list.
func (m *lockManager) releaseAll(holder string, reqs []LockReq) {
	m.mu.Lock()
	defer m.mu.Unlock()
	for _, r := range reqs {
		hh := m.held[r.Name]
		for i := 0; i < len(hh); i++ {
			if hh[i].holder == holder && hh[i].mode == r.Mode {
				hh = append(hh[:i], hh[i+1:]...)
				break
			}
		}
		if len(hh) == 0 {
			delete(m.held, r.Name)
		} else {
			m.held[r.Name] = hh
		}
	}
}

// holdersSnapshot returns a sorted snapshot of currently-held locks.
// Used in deadlock event emission.
func (m *lockManager) holdersSnapshot(filterNames map[string]bool) map[string]interface{} {
	m.mu.Lock()
	defer m.mu.Unlock()
	out := map[string]interface{}{}
	for name, hh := range m.held {
		if filterNames != nil && !filterNames[name] {
			continue
		}
		if len(hh) == 0 {
			continue
		}
		// Exclusive: single holder descriptor.
		if hh[0].mode == "exclusive" {
			out[name] = map[string]interface{}{
				"mode":   "exclusive",
				"holder": hh[0].holder,
			}
		} else {
			names := []string{}
			for _, h := range hh {
				names = append(names, h.holder)
			}
			sort.Strings(names)
			out[name] = map[string]interface{}{
				"mode":    "shared",
				"holders": names,
			}
		}
	}
	return out
}

// locksToEventList formats a request set into [{name, mode}, ...] for events.
func locksToEventList(reqs []LockReq) []map[string]string {
	out := make([]map[string]string, 0, len(reqs))
	for _, r := range reqs {
		out = append(out, map[string]string{"name": r.Name, "mode": r.Mode})
	}
	return out
}

// locksConflict reports whether two request sets have any conflicting lock.
// Used by flowr graph dotted-edge logic.
func locksConflict(a, b []LockReq, lockByName map[string]*LockDecl) bool {
	am := map[string]string{}
	for _, r := range a {
		am[r.Name] = r.Mode
	}
	for _, r := range b {
		if m, ok := am[r.Name]; ok {
			if m == "exclusive" || r.Mode == "exclusive" {
				return true
			}
			// shared vs shared: conflict only if capacity < 2.
			decl := lockByName[r.Name]
			cap := 1
			if decl != nil {
				cap = decl.Capacity
			}
			if cap < 2 {
				return true
			}
		}
	}
	return false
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
	_ = red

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

	// Build parent env early (needed by dry-run and normal path).
	parentEnvEarly := map[string]string{}
	for _, e := range os.Environ() {
		p := strings.SplitN(e, "=", 2)
		if len(p) == 2 {
			parentEnvEarly[p[0]] = p[1]
		}
	}

	// --- Resume: load prior report for inherited steps ---
	priorStepStatuses := map[string]string{} // expanded name -> prior terminal status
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
		// Copy over any prior output.json files and parse.
		priorStepsDir := filepath.Join(".flowr", "runs", opts.resume, "steps")
		for nm, st := range priorStepStatuses {
			if st == "ok" || st == "cached" || st == "conditionally_skipped" || st == "skipped" {
				src := filepath.Join(priorStepsDir, nm, "output.json")
				if data, err := os.ReadFile(src); err == nil {
					data = red.redactBytes(data)
					if obj, err := parseOutputObject(data); err == nil {
						priorOutputs[nm] = obj
					}
				}
			}
		}
	}

	// Parent env (reused from early pre-dry-run build).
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
			// Defer eval if ${step.} refs remain.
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

	// Also validate hooks: interpolate them with a restricted resolver tier.
	hookBuiltins := map[string]string{
		"FLOWR_RUN_ID":   runID,
		"FLOWR_WORKFLOW": absWF,
	}
	hookResolvers := []func(string) (string, bool){
		paramsResolver,
		func(n string) (string, bool) { v, ok := wf.Env[n]; return v, ok },
		func(n string) (string, bool) { v, ok := parentEnv[n]; return v, ok },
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

	runDir := filepath.Join(".flowr", "runs", runID)
	stepsDir := filepath.Join(runDir, "steps")
	if opts.dryRun {
		if err := os.MkdirAll(runDir, 0o755); err != nil {
			exitf(1, "cannot create run dir: %v", err)
		}
	} else {
		if err := os.MkdirAll(stepsDir, 0o755); err != nil {
			exitf(1, "cannot create run dir: %v", err)
		}
	}
	if err := os.WriteFile(filepath.Join(runDir, "workflow.yaml.snapshot"), rawBytes, 0o644); err != nil {
		exitf(1, "cannot write workflow snapshot: %v", err)
	}
	if resumeActive {
		for nm := range priorOutputs {
			src := filepath.Join(".flowr", "runs", opts.resume, "steps", nm, "output.json")
			if data, err := os.ReadFile(src); err == nil {
				data = red.redactBytes(data)
				newDir := filepath.Join(stepsDir, nm)
				_ = os.MkdirAll(newDir, 0o755)
				_ = os.WriteFile(filepath.Join(newDir, "output.json"), data, 0o644)
			}
		}
	}
	globalSinkRedactor = red
	defer func() { globalSinkRedactor = nil }()

	if opts.dryRun {
		runDryRun(wfPath, absWF, runDir, runID, opts, wf, eg, onlyExp, skipExp, parentEnvEarly, poolCPU, poolMem, red)
		return
	}

	evF, err := os.Create(filepath.Join(runDir, "events.ndjson"))
	if err != nil {
		exitf(1, "cannot create events.ndjson: %v", err)
	}
	defer evF.Close()
	if resumeActive {
		if data, err := os.ReadFile(filepath.Join(".flowr", "runs", opts.resume, "events.ndjson")); err == nil && len(data) > 0 {
			sanitized := red.redactBytes(data)
			_, _ = evF.Write(sanitized)
			if !bytes.HasSuffix(sanitized, []byte("\n")) {
				_, _ = evF.Write([]byte("\n"))
			}
		}
	}
	ew := &eventWriter{f: evF, red: red}
	var startedAt time.Time
	if !resumeActive {
		ew.write(map[string]interface{}{
			"ts":           nowTS(),
			"event":        "run_started",
			"run_id":       runID,
			"max_parallel": opts.maxPar,
		})
		startedAt = ew.ts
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
		startedAt = ew.ts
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

	// F24: Lock manager for this run.
	lockMgr := newLockManager(wf)
	// lockWaitStart[name] is the first time the step was observed ready-but-blocked.
	lockWaitStart := map[string]time.Time{}
	// deadlockEmitted guards the one-shot lock_deadlock emission.
	deadlockEmitted := false

	onStartFailed := false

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

	// F27: compute the tag closure. If --tag is supplied, every step outside
	// the closure is forcibly marked filter_skipped (see status loop below).
	tagClosure := map[string]bool{}
	tagClosureAll := false
	if len(opts.tags) == 0 {
		tagClosureAll = true
	} else {
		// Validate every --tag value appears somewhere in the declared universe.
		universe := map[string]bool{}
		for _, st := range eg.Steps {
			for _, t := range st.Tags {
				universe[t] = true
			}
		}
		for _, t := range opts.tags {
			if !universe[t] {
				exitf(3, "unknown tag: %s", t)
			}
		}
		// Selected set S: expanded steps whose tag set intersects --tag values.
		sel := map[string]bool{}
		for _, st := range eg.Steps {
			for _, t := range st.Tags {
				if opts.tagsSet[t] {
					sel[st.Name] = true
					break
				}
			}
		}
		// Closure C = S ∪ needs_closure(S). Walk predecessors backwards.
		q := []string{}
		for n := range sel {
			tagClosure[n] = true
			q = append(q, n)
		}
		for len(q) > 0 {
			n := q[0]
			q = q[1:]
			for _, p := range predsOfExp[n] {
				if !tagClosure[p] {
					tagClosure[p] = true
					q = append(q, p)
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
	// F27: filter_skipped tracks which steps are excluded purely by the --tag
	// closure (not by only/skip). These must remain filter_skipped even when
	// resume would otherwise inherit them, and must not trigger on_failure.
	filterSkipped := map[string]bool{}
	for _, st := range eg.Steps {
		status[st.Name] = "pending"
		results[st.Name] = &stepResult{Name: st.Name, Status: "pending", RetryAttempts: []int{}}
		results[st.Name].Cacheable = len(st.Inputs) > 0 || len(st.Outputs) > 0
		// F27: copy declared tags into result entry (sorted already by parse time).
		if len(st.Tags) > 0 {
			results[st.Name].Tags = append([]string(nil), st.Tags...)
		}
		// F27: tag closure wins first in the composition order. On a resumed
		// run, an inherited step outside the tag closure stays inherited (see
		// resume-aware check below). Otherwise, outside the closure means
		// filter_skipped for this run.
		if !tagClosureAll && !tagClosure[st.Name] {
			priorInherits := false
			if resumeActive {
				if prior, ok := priorStepStatuses[st.Name]; ok {
					switch prior {
					case "ok", "cached", "conditionally_skipped", "skipped":
						priorInherits = true
					}
				}
			}
			if !priorInherits {
				status[st.Name] = "filter_skipped"
				results[st.Name].Status = "filter_skipped"
				filterSkipped[st.Name] = true
				continue
			}
		}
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
	var mu sync.Mutex
	sigCh := make(chan os.Signal, 2)
	signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
	defer signal.Stop(sigCh)
	done := make(chan string, len(eg.Steps))
	running := 0
	halted := false
	orderAttempted := []string{}
	cacheHits := []string{}
	cacheMisses := []string{}
	// F28: budget state. retriesUsed tracks retry attempts launched (attempt
	// index >= 2). budgetExceeded signals the scheduler to halt just like the
	// existing on_failure halt protocol; budgetExceededReason records which
	// limit fired first ("wall_ms" or "max_retries").
	var retriesUsed int64
	budgetExceeded := false
	budgetExceededReason := ""
	budgetExceededEmitted := false
	// Snapshot-of-emission values for the budget_exceeded event + report.
	var emittedWallMsUsed int64
	var emittedRetriesUsed int64
	budgetWallMs := wf.BudgetWallMs
	budgetMaxRetries := wf.BudgetMaxRetries
	// F28: retry-budget gate. Called from per-step retry loops with mu held by
	// the caller (the attempt wrapper goroutine does its own locking around
	// runExpStep so we acquire mu here for the counter bump). Returns true to
	// block the retry and request a budget_exceeded halt.
	gate := &budgetGate{}
	budgetNeedsHalt := false
	gate.onRetry = func() bool {
		mu.Lock()
		defer mu.Unlock()
		if budgetExceeded {
			// Already in halt; subsequent retries are all blocked.
			return true
		}
		if budgetMaxRetries > 0 {
			// Check if this increment would cross the limit.
			if retriesUsed+1 > int64(budgetMaxRetries) {
				// Pre-empt; flag the scheduler tick to emit budget_exceeded.
				budgetNeedsHalt = true
				return true
			}
		}
		retriesUsed++
		return false
	}

	// Resource tracking
	usedCPU := 0
	usedMem := 0
	peakCPU := 0
	peakMem := 0
	reservedByStep := map[string][2]int{} // name -> [cpu, mem]

	runningProcs := map[string]*procHandleStub{}
	terminateRunning := func() {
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
	}
	cancelPending := func() {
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

	resolveReadyState := func(name string) (string, []string, map[string]string, map[string]string, string, bool, bool, string) {
		idx := eg.NameToIdx[name]
		st := &eg.Steps[idx]
		cmdStr := preparedCmd[idx]
		pipeStages := append([]string(nil), preparedPipe[idx]...)
		envMap := cloneStrMap(preparedEnv[idx])
		hashEnv := cloneStrMap(preparedHashEnv[idx])
		whenExpr := preparedWhen[idx]
		whenKnown := !st.HasWhen
		whenBool := true

		if strings.Contains(cmdStr, "${step.") {
			resolved, e := secondPassInterpolate(cmdStr, st.MatrixVals, outSpec)
			if e != nil {
				return "", nil, nil, nil, "", false, false, e.Error()
			}
			cmdStr = resolved
		}
		for i, ps := range pipeStages {
			if strings.Contains(ps, "${step.") {
				resolved, e := secondPassInterpolate(ps, st.MatrixVals, outSpec)
				if e != nil {
					return "", nil, nil, nil, "", false, false, e.Error()
				}
				pipeStages[i] = resolved
			}
		}
		for k, v := range envMap {
			if strings.Contains(v, "${step.") {
				resolved, e := secondPassInterpolate(v, st.MatrixVals, outSpec)
				if e != nil {
					return "", nil, nil, nil, "", false, false, e.Error()
				}
				envMap[k] = resolved
			}
		}
		for k, v := range hashEnv {
			if strings.Contains(v, "${step.") {
				resolved, e := secondPassInterpolate(v, st.MatrixVals, outSpec)
				if e != nil {
					return "", nil, nil, nil, "", false, false, e.Error()
				}
				hashEnv[k] = resolved
			}
		}
		if st.HasWhen {
			if preparedWhenDeferred[idx] {
				resolved, e := secondPassInterpolate(whenExpr, st.MatrixVals, outSpec)
				if e != nil {
					return "", nil, nil, nil, "", false, false, e.Error()
				}
				whenExpr = resolved
			}
			b, e := evalWhen(whenExpr)
			if e != nil {
				return "", nil, nil, nil, "", false, false, e.Error()
			}
			whenKnown = true
			whenBool = b
		}
		return cmdStr, pipeStages, envMap, hashEnv, whenExpr, whenKnown, whenBool, ""
	}

	startStep := func(name string) {
		idx := eg.NameToIdx[name]
		st := &eg.Steps[idx]
		cmdStr, pipeStages, envMap, _, _, _, _, errMsg := resolveReadyState(name)
		if errMsg != "" {
			results[name].Status = "failed"
			status[name] = "failed"
			results[name].Error = "missing_step_output"
			stderrf("step %s: %s\n", name, errMsg)
			orderAttempted = append(orderAttempted, name)
			cacheMisses = append(cacheMisses, name)
			go func() { done <- name }()
			return
		}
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
			r := runExpStep(ctxRun, st, cmdStr, pipeStages, envMap, runDir, ew, &mu, runningProcs, resourcesActive, gate)
			mu.Lock()
			prev := results[name]
			r.CacheKey = prev.CacheKey
			r.Cacheable = prev.Cacheable
			// F24: preserve lock bookkeeping captured before the goroutine launched.
			r.LocksRequested = prev.LocksRequested
			r.LocksWaitMs = prev.LocksWaitMs
			// F27: preserve tags captured at status-init time (runExpStep does
			// not re-populate this slice because tag metadata is workflow-level).
			if len(prev.Tags) > 0 {
				r.Tags = append([]string(nil), prev.Tags...)
			}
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
					obj, jerr := parseOutputObject(data)
					if jerr != nil {
						results[name].Status = "failed"
						status[name] = "failed"
						results[name].Error = "bad_output_json"
						stderrf("step %s: bad_output_json: %v\n", name, jerr)
					} else {
						stepOutputs[name] = obj
						_ = os.WriteFile(outPath, data, 0o644)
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
			mu.Unlock()
			done <- name
		}()
	}

	// F27: emit step_filter_skipped events first (lexicographic on step) so the
	// scheduler reports the complete filter-skipped set before any step_started
	// or step_skipped event. The reason is always "tag_filter" for this release;
	// the field is reserved for future exclusion paths.
	{
		filtered := []string{}
		for n, s := range status {
			if s == "filter_skipped" {
				filtered = append(filtered, n)
			}
		}
		sort.Strings(filtered)
		for _, n := range filtered {
			ew.write(map[string]interface{}{
				"ts":     nowTS(),
				"event":  "step_filter_skipped",
				"step":   n,
				"reason": "tag_filter",
			})
		}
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

	if wf.Hooks.HasOnStart {
		rc := runHook("on_start", interpOnStart)
		if rc != 0 {
			onStartFailed = true
		}
	}
	if onStartFailed {
		for _, st := range eg.Steps {
			if status[st.Name] == "pending" {
				status[st.Name] = "cancelled"
				results[st.Name].Status = "cancelled"
			}
		}
	}

	// Attempt cache lookup for every cacheable step before the scheduling loop.
	// We iterate in lexicographic order; for steps with dependencies, we can
	// only cache-hit once deps are resolved (because cache hit is allowed even
	// if deps haven't run? No — a cached step is observed at the point scheduler
	// would launch it. So we must wait for deps to be ok/cached before cache-lookup).
	// We defer cache lookup into the scheduler loop below.

	// cacheCheck: returns (hit bool, keyStr string, err string). If err != "", step fails with that message.
	cacheCheck := func(name string, st *ExpStep) (bool, string, string) {
		if !(len(st.Inputs) > 0 || len(st.Outputs) > 0) {
			return false, "", ""
		}
		cmdStr, _, _, hashEnv, _, _, _, errMsg := resolveReadyState(name)
		if errMsg != "" {
			return false, "", errMsg
		}
		key, _, err := computeCacheKey(cmdStr, hashEnv, st.MatrixVals, st.Inputs, st.Outputs)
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

	go func() {
		<-sigCh
		mu.Lock()
		defer mu.Unlock()
		if halted {
			return
		}
		halted = true
		cancelRun()
		terminateRunning()
		cancelPending()
	}()

	// F28: haltForBudget triggers the same cancellation protocol as on_failure:
	// SIGTERM every running step, 500ms grace, SIGKILL; mark pending steps
	// cancelled. Must be called with mu held.
	haltForBudget := func(reason string) {
		if budgetExceededEmitted {
			return
		}
		budgetExceeded = true
		budgetExceededReason = reason
		halted = true
		cancelRun()
		elapsed := time.Since(startedAt).Milliseconds()
		reportedRetries := retriesUsed
		if reason == "max_retries" {
			// The increment that would have crossed the limit is what triggers
			// the event; report limit+1 for visibility.
			reportedRetries = int64(budgetMaxRetries) + 1
		}
		emittedWallMsUsed = elapsed
		emittedRetriesUsed = reportedRetries
		ew.write(map[string]interface{}{
			"ts":             nowTS(),
			"event":          "budget_exceeded",
			"reason":         reason,
			"wall_ms_used":   elapsed,
			"wall_ms_limit":  int64(budgetWallMs),
			"retries_used":   reportedRetries,
			"retries_limit":  int64(budgetMaxRetries),
		})
		budgetExceededEmitted = true
		terminateRunning()
		// Pending steps become cancelled (no error). Running steps will be
		// reaped and transition to failed with error="budget_exceeded" below.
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

	for {
		mu.Lock()
		// F28: wall-clock budget check. Poll at every scheduler tick — this is
		// checked both before launching new steps and on each completion, so a
		// single long-running step cannot defer the check forever. Skipped when
		// lock_deadlock has already fired (that event wins per spec precedence).
		if budgetWallMs > 0 && !budgetExceeded && !deadlockEmitted {
			if time.Since(startedAt).Milliseconds() >= int64(budgetWallMs) {
				haltForBudget("wall_ms")
			}
		}
		// F28: retry-budget halt check. Triggered by the gate callback when a
		// retry would cross max_retries. The actual pre-empted retry has
		// already been decided in the step goroutine; we emit the scheduler
		// event and drain here. Mutually exclusive with lock_deadlock.
		if budgetNeedsHalt && !budgetExceeded && !deadlockEmitted {
			budgetNeedsHalt = false
			haltForBudget("max_retries")
		}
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
						LockReqs:      append([]LockReq(nil), bst.LockReqs...),
						Tags:          append([]string(nil), bst.Tags...),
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
				if st.HasWhen {
					_, _, _, _, whenExpr, whenKnown, whenBool, errMsg := resolveReadyState(name)
					if errMsg != "" {
						results[name].Status = "failed"
						status[name] = "failed"
						results[name].Error = "missing_step_output"
						stderrf("step %s: %s\n", name, errMsg)
						orderAttempted = append(orderAttempted, name)
						cacheMisses = append(cacheMisses, name)
						ready[i] = ""
						if st.OnFailure == "halt" {
							halted = true
							cancelRun()
							terminateRunning()
							cancelPending()
							break
						}
						skipSubtree(name, "dependency_failed")
						continue
					}
					if whenKnown && !whenBool {
						markCondSkipped(name, whenExpr)
						ready[i] = ""
					}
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
					hit, key, errmsg := cacheCheck(name, st)
					if errmsg != "" {
						// Missing input: fail this step; handle halt/continue implications.
						markCacheKeyError(name, errmsg)
						ready[i] = ""
						// Halt or continue semantics
						if st.OnFailure == "halt" {
							halted = true
							cancelRun()
							terminateRunning()
							cancelPending()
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
					// F24: populate LocksRequested for reporting.
					if len(st.LockReqs) > 0 && len(results[name].LocksRequested) == 0 {
						results[name].LocksRequested = append([]LockReq(nil), st.LockReqs...)
					}
					if len(st.LockReqs) > 0 {
						if _, ok := lockWaitStart[name]; !ok {
							lockWaitStart[name] = time.Now()
						}
						if !lockMgr.tryAcquireAll(name, st.LockReqs) {
							// blocked; move on.
							continue
						}
						var waited int64
						if start, ok := lockWaitStart[name]; ok {
							waited = time.Since(start).Milliseconds()
							delete(lockWaitStart, name)
						}
						results[name].LocksWaitMs += waited
						ew.write(map[string]interface{}{
							"ts":      nowTS(),
							"event":   "lock_acquired",
							"step":    name,
							"locks":   locksToEventList(st.LockReqs),
							"wait_ms": waited,
						})
					}
					running++
					startStep(name)
				}
				// F24: deadlock detection. If nobody is running and at least one
				// ready step is lock-blocked while locks are held, emit the event.
				if !deadlockEmitted && running == 0 {
					blocked := []string{}
					allHaveLocks := true
					for _, name := range ready {
						if name == "" {
							continue
						}
						if status[name] != "pending" {
							continue
						}
						idx := eg.NameToIdx[name]
						stx := &eg.Steps[idx]
						if len(stx.LockReqs) == 0 {
							allHaveLocks = false
							break
						}
						if !lockMgr.tryAcquireAll(name+"::probe", nil) {
							// dummy
						}
						blocked = append(blocked, name)
					}
					if allHaveLocks && len(blocked) > 0 {
						snap := lockMgr.holdersSnapshot(nil)
						if len(snap) > 0 {
							sort.Strings(blocked)
							ew.write(map[string]interface{}{
								"ts":      nowTS(),
								"event":   "lock_deadlock",
								"blocked": blocked,
								"holders": snap,
							})
							deadlockEmitted = true
							for _, n := range blocked {
								r := results[n]
								r.Status = "failed"
								r.Error = "lock_deadlock"
								r.Attempts = 0
								r.ExitCode = nil
								r.DurationMs = 0
								r.StartedAt = nil
								r.EndedAt = nil
								r.RetryAttempts = []int{}
								r.TimedOut = false
								status[n] = "failed"
							}
						}
					}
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

		// F28 fix: wait for a step completion OR the wall_ms deadline, whichever
		// comes first. Without this, a single long-running step can defer the
		// budget check indefinitely because the scheduler only tests the budget
		// between ticks (and ticks only fire on completions).
		var budgetTimer <-chan time.Time
		if budgetWallMs > 0 && !budgetExceeded && !deadlockEmitted {
			remaining := int64(budgetWallMs) - time.Since(startedAt).Milliseconds()
			if remaining < 0 {
				remaining = 0
			}
			budgetTimer = time.After(time.Duration(remaining) * time.Millisecond)
		}
		var name string
		select {
		case name = <-done:
		case <-budgetTimer:
			mu.Lock()
			if budgetWallMs > 0 && !budgetExceeded && !deadlockEmitted &&
				time.Since(startedAt).Milliseconds() >= int64(budgetWallMs) {
				haltForBudget("wall_ms")
			}
			mu.Unlock()
			// After tripping budget, still wait for steps to drain (they are
			// being SIGTERMed by haltForBudget). Loop back to reap them via
			// the normal <-done path.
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
		// F24: release any held locks and emit lock_released.
		if len(st.LockReqs) > 0 {
			lockMgr.releaseAll(name, st.LockReqs)
			ew.write(map[string]interface{}{
				"ts":    nowTS(),
				"event": "lock_released",
				"step":  name,
				"locks": locksToEventList(st.LockReqs),
			})
		}
		// F28: a running step reaped by the budget halt records error
		// "budget_exceeded" unless a higher-precedence per-step error (timeout,
		// lock_deadlock) already won. Precedence chain per R7 spec:
		//   missing_output > missing_step_output > missing_artifact >
		//     bad_output_json > timeout > lock_deadlock > budget_exceeded > <none>
		// When the wall_ms budget trips mid-run, the process is SIGTERMed by
		// haltForBudget and typically returns a non-zero signalled exit; but
		// if SIGTERM races the natural exit or bash returns 0 anyway, the step
		// result may come back Status="ok". Downgrade it to failed here so the
		// global status and per-step error reflect the budget trip.
		if budgetExceeded && (r.Status == "ok" || r.Status == "failed") && r.Error == "" {
			r.Status = "failed"
			r.Error = "budget_exceeded"
			status[name] = "failed"
			results[name].Status = "failed"
			results[name].Error = "budget_exceeded"
		}
		if r.Status == "ok" {
			// proceed
		} else if budgetExceeded {
			// F28: budget halt already drained pendings and initiated SIGTERM.
			// Avoid re-running the halt protocol for each reaped step — this
			// would emit duplicate step_skipped events.
		} else {
			if st.OnFailure == "halt" {
				halted = true
				cancelRun()
				terminateRunning()
				cancelPending()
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
	// F24: locks_summary.
	lockDeclNames := []string{}
	for _, d := range wf.Locks {
		lockDeclNames = append(lockDeclNames, d.Name)
	}
	sort.Strings(lockDeclNames)
	if lockDeclNames == nil {
		lockDeclNames = []string{}
	}
	var totalLockWait int64
	for _, st := range eg.Steps {
		r := results[st.Name]
		if r == nil {
			continue
		}
		if r.Status == "inherited" {
			continue
		}
		totalLockWait += r.LocksWaitMs
	}
	var acquisitionsCount int64
	if lockMgr != nil {
		acquisitionsCount = lockMgr.acqCount
	}
	locksSummary := map[string]interface{}{
		"declared":      lockDeclNames,
		"acquisitions":  acquisitionsCount,
		"total_wait_ms": totalLockWait,
		"deadlocked":    deadlockEmitted,
	}
	// F27: tags_filter + tags_summary top-level fields (always present; neutral
	// values when no filtering / no declared tags).
	tagsSelectedOut := []string{}
	for _, t := range opts.tags {
		tagsSelectedOut = append(tagsSelectedOut, t)
	}
	sort.Strings(tagsSelectedOut)
	tagsDedup := []string{}
	tsSeen := map[string]bool{}
	for _, t := range tagsSelectedOut {
		if !tsSeen[t] {
			tsSeen[t] = true
			tagsDedup = append(tagsDedup, t)
		}
	}
	tagsSelectedOut = tagsDedup
	// closure: when --tag is empty, list every expanded step.
	tagsClosureOut := []string{}
	if tagClosureAll {
		for _, st := range eg.Steps {
			tagsClosureOut = append(tagsClosureOut, st.Name)
		}
	} else {
		for n := range tagClosure {
			tagsClosureOut = append(tagsClosureOut, n)
		}
	}
	sort.Strings(tagsClosureOut)
	if tagsClosureOut == nil {
		tagsClosureOut = []string{}
	}
	declaredTagsSet := map[string]bool{}
	for _, st := range eg.Steps {
		for _, t := range st.Tags {
			declaredTagsSet[t] = true
		}
	}
	declaredTagsOut := []string{}
	for t := range declaredTagsSet {
		declaredTagsOut = append(declaredTagsOut, t)
	}
	sort.Strings(declaredTagsOut)
	if declaredTagsOut == nil {
		declaredTagsOut = []string{}
	}
	filterSkippedSteps := []string{}
	for _, st := range eg.Steps {
		r := results[st.Name]
		if r != nil && r.Status == "filter_skipped" {
			filterSkippedSteps = append(filterSkippedSteps, st.Name)
		}
	}
	sort.Strings(filterSkippedSteps)
	if filterSkippedSteps == nil {
		filterSkippedSteps = []string{}
	}
	tagsFilterReport := map[string]interface{}{
		"selected": tagsSelectedOut,
		"closure":  tagsClosureOut,
	}
	tagsSummaryReport := map[string]interface{}{
		"declared_tags":        declaredTagsOut,
		"filter_skipped_count": len(filterSkippedSteps),
		"filter_skipped_steps": filterSkippedSteps,
	}
	// F28: budget_summary top-level field (always present). wall_ms_used
	// equals total_duration_ms by construction. retries_used is the counter's
	// value at run end, clamped at limit+1 if the event fired.
	wallMsUsedOut := endedAt.Sub(startedAt).Milliseconds()
	retriesUsedOut := retriesUsed
	var exceededReasonOut interface{} = nil
	if budgetExceededEmitted {
		exceededReasonOut = budgetExceededReason
		if budgetExceededReason == "max_retries" {
			retriesUsedOut = emittedRetriesUsed
		}
		if budgetExceededReason == "wall_ms" {
			// wall_ms_used may exceed limit by a small amount due to the
			// "check-on-tick" semantics; emittedWallMsUsed captured the value
			// observed when the scheduler decided to halt, but we continue to
			// report the actual elapsed from the run_finished emission.
			_ = emittedWallMsUsed
		}
	}
	budgetSummaryReport := map[string]interface{}{
		"wall_ms_used":    wallMsUsedOut,
		"wall_ms_limit":   int64(budgetWallMs),
		"retries_used":    retriesUsedOut,
		"retries_limit":   int64(budgetMaxRetries),
		"exceeded":        budgetExceededEmitted,
		"exceeded_reason": exceededReasonOut,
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
		"locks_summary":     locksSummary,
		"params":            paramsOut,
		"tags_filter":       tagsFilterReport,
		"tags_summary":      tagsSummaryReport,
		"budget_summary":    budgetSummaryReport,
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
	if r.Status == "skipped" || r.Status == "cancelled" || r.Status == "conditionally_skipped" || r.Status == "inherited" || r.Status == "filter_skipped" {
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
	if r.Status == "conditionally_skipped" || r.Status == "filter_skipped" {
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
	if r.Status == "conditionally_skipped" || r.Status == "skipped" || r.Status == "cancelled" || r.Status == "cached" || r.Status == "inherited" || r.Status == "filter_skipped" {
		ra = []int{}
	}
	entry["retry_attempts"] = ra
	// F28: retry_count per-step (always present). Non-executed statuses carry 0.
	retryCount := len(ra)
	entry["retry_count"] = retryCount
	// F27: tags always present (sorted, empty list when undeclared).
	tagsOut := append([]string(nil), r.Tags...)
	if tagsOut == nil {
		tagsOut = []string{}
	}
	entry["tags"] = tagsOut
	if r.Error != "" {
		entry["error"] = r.Error
	}
	// artifacts per-step (always present)
	artOut := []map[string]interface{}{}
	neutral := r.Status == "skipped" || r.Status == "cached" ||
		r.Status == "cancelled" || r.Status == "conditionally_skipped" ||
		r.Status == "inherited" || r.Status == "filter_skipped"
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
	// F24: locks_requested + locks_wait_ms always present.
	locksReqOut := []map[string]interface{}{}
	if !neutral && len(r.LocksRequested) > 0 {
		for _, lr := range r.LocksRequested {
			locksReqOut = append(locksReqOut, map[string]interface{}{
				"name": lr.Name,
				"mode": lr.Mode,
			})
		}
	}
	entry["locks_requested"] = locksReqOut
	if neutral {
		entry["locks_wait_ms"] = int64(0)
	} else {
		entry["locks_wait_ms"] = r.LocksWaitMs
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

// F28: budgetGate coordinates retry-budget pre-emption between the scheduler
// and per-step retry loops. The gate callback is consulted immediately before
// an attempt >= 2 is launched (after the delay has elapsed). When the callback
// returns true the retry is pre-empted: the step's final status stays "failed"
// with the prior-attempt's exit code, and the scheduler emits the one-shot
// budget_exceeded event.
type budgetGate struct {
	// onRetry, when non-nil, is invoked before each retry attempt. It must
	// atomically increment the shared retriesUsed counter and compare against
	// the declared max. Returns (gateBlocks=true) when the retry should be
	// pre-empted — in that case the step result remains in the prior-attempt
	// failure shape.
	onRetry func() bool
}

func runExpStep(ctx context.Context, st *ExpStep, cmdStr string, pipeStages []string, envMap map[string]string, runDir string, ew *eventWriter, mu *sync.Mutex, runningProcs map[string]*procHandleStub, resourcesActive bool, gate *budgetGate) stepResult {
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

	retryDelayMs := 0
	for attempt := 1; attempt <= maxAttempts; attempt++ {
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
			// F28: retry-budget gate check. Consulted AFTER the delay has been
			// slept and BEFORE this attempt's step_started is emitted. If the
			// gate blocks, this retry is not started; the step result stays in
			// the prior attempt's failed shape with error="budget_exceeded"
			// (set in the caller based on the precedence chain). The attempt
			// that was blocked is not counted in .Attempts and its delay is
			// not appended to RetryAttempts.
			if gate != nil && gate.onRetry != nil {
				if gate.onRetry() {
					ended := time.Now().UTC()
					r.EndedAt = &ended
					r.DurationMs = ended.Sub(started).Milliseconds()
					ec := finalExit
					r.ExitCode = &ec
					r.Status = "failed"
					// Only set budget_exceeded when no higher-precedence
					// per-step error is already recorded (e.g. timeout on the
					// prior terminated attempt wins per R7 spec).
					if r.Error == "" && !r.TimedOut {
						r.Error = "budget_exceeded"
					} else if r.TimedOut && r.Error == "" {
						r.Error = "timeout"
					}
					return r
				}
			}
			r.RetryAttempts = append(r.RetryAttempts, retryDelayMs)
		}
		r.Attempts = attempt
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
		// F21: on timeout, do NOT rewrite the OS-reported exit code. Keep the
		// exec.ExitError reported code (typically -1/137 or -15/143 after SIGKILL).
		if timedOut {
			// If not already a signalled code, leave it as the OS saw it.
			// The R4 code rewrote to 124; per F21 we must not do that.
			// Use -15 equivalent: 143 if SIGTERM reaped, 137 if SIGKILL.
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
	// F27: tag closure. Validate tags against declared set; exit 3 if unknown.
	// Closure = selected steps (any step carrying any selected tag) ∪ all
	// predecessors. Intersect with existing `included` (composes AFTER only/skip).
	declaredTagSet := map[string]bool{}
	for _, st := range eg.Steps {
		for _, t := range st.Tags {
			declaredTagSet[t] = true
		}
	}
	tagClosureDry := map[string]bool{}
	tagClosureDryAll := false
	if len(opts.tags) > 0 {
		for _, t := range opts.tags {
			if !declaredTagSet[t] {
				exitf(3, "unknown tag: %s", t)
			}
		}
		sel := map[string]bool{}
		for _, st := range eg.Steps {
			for _, t := range st.Tags {
				if opts.tagsSet[t] {
					sel[st.Name] = true
					break
				}
			}
		}
		q := []string{}
		for n := range sel {
			tagClosureDry[n] = true
			q = append(q, n)
		}
		for len(q) > 0 {
			n := q[0]
			q = q[1:]
			for _, p := range predsOf[n] {
				if !tagClosureDry[p] {
					tagClosureDry[p] = true
					q = append(q, p)
				}
			}
		}
		for n := range included {
			if !tagClosureDry[n] {
				delete(included, n)
			}
		}
	} else {
		tagClosureDryAll = true
	}
	_ = tagClosureDryAll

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
			c, p, env, cacheEnv, err := resolveEffective(&st, runID, parentEnv)
			if err != nil {
				exitf(4, "%s", err.Error())
			}
			effEnv = env
			hashEnv = cacheEnv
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
		hasDeferredStepRef := strings.Contains(cmdInterp, "${step.")
		if !hasDeferredStepRef {
			for _, s := range pipeInterp {
				if strings.Contains(s, "${step.") {
					hasDeferredStepRef = true
					break
				}
			}
		}
		if !hasDeferredStepRef {
			for _, v := range hashEnv {
				if strings.Contains(v, "${step.") {
					hasDeferredStepRef = true
					break
				}
			}
		}
		if cacheable && !st.IsForeachBase {
			var keyStr string
			var err error
			keyStr, _, err = computeCacheKey(cmdInterp, hashEnv, st.MatrixVals, st.Inputs, st.Outputs)
			if err == nil {
				cacheKey = keyStr
				if !opts.noCache && !hasDeferredStepRef {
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
		// F24: locks_requested per plan step.
		locksReqPlan := []map[string]interface{}{}
		for _, lr := range st.LockReqs {
			locksReqPlan = append(locksReqPlan, map[string]interface{}{
				"name": lr.Name,
				"mode": lr.Mode,
			})
		}
		// F27: per-step tags (sorted, empty if none).
		tagsOut := append([]string(nil), st.Tags...)
		sort.Strings(tagsOut)
		if tagsOut == nil {
			tagsOut = []string{}
		}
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
			"locks_requested":     locksReqPlan,
			"tags":                tagsOut,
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
	// F24: locks_declared.
	planLocksDeclared := []string{}
	for _, d := range wf.Locks {
		planLocksDeclared = append(planLocksDeclared, d.Name)
	}
	sort.Strings(planLocksDeclared)
	if planLocksDeclared == nil {
		planLocksDeclared = []string{}
	}
	// F27: tags_filter summary.
	tagsSelDry := append([]string(nil), opts.tags...)
	sort.Strings(tagsSelDry)
	tagsSelDry = dedupStrings(tagsSelDry)
	if tagsSelDry == nil {
		tagsSelDry = []string{}
	}
	tagsClosureDryList := []string{}
	if len(opts.tags) > 0 {
		for n := range tagClosureDry {
			if included[n] {
				tagsClosureDryList = append(tagsClosureDryList, n)
			}
		}
	} else {
		for n := range included {
			tagsClosureDryList = append(tagsClosureDryList, n)
		}
	}
	sort.Strings(tagsClosureDryList)
	if tagsClosureDryList == nil {
		tagsClosureDryList = []string{}
	}
	tagsFilterPlan := map[string]interface{}{
		"selected": tagsSelDry,
		"closure":  tagsClosureDryList,
	}
	// F28: budget block.
	budgetPlan := map[string]interface{}{
		"wall_ms":     wf.BudgetWallMs,
		"max_retries": wf.BudgetMaxRetries,
	}
	plan := map[string]interface{}{
		"run_id":         runID,
		"workflow_file":  absWF,
		"max_parallel":   opts.maxPar,
		"resources": map[string]int{
			"cpu":       poolCPU,
			"memory_mb": poolMem,
		},
		"steps":          stepList,
		"layers":         layers,
		"hooks":          hooks,
		"secrets":        map[string]interface{}{"declared": declaredSecrets},
		"params":         planParams,
		"locks_declared": planLocksDeclared,
		"tags_filter":    tagsFilterPlan,
		"budget":         budgetPlan,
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
	// F27: --tag is rejected by replay. Check the flag set up-front so the
	// message wins over any later parse error for unsupported flags.
	for _, a := range args[1:] {
		if a == "--tag" || strings.HasPrefix(a, "--tag=") {
			exitf(4, "unsupported flag for replay: --tag")
		}
	}
	oldID := args[0]
	// C3: validate prior run-id with the R7 regex + edge-rule checks. Runs
	// created under R1–R6 rules pass unchanged (they contain no '.'); runs
	// created under R7 rules with dotted ids are also accepted.
	if !validateRunID(oldID) {
		exitf(4, "invalid --run-id: %s", oldID)
	}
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
	// F27: --tag flag set for graph. Duplicate detection mirrors run.
	var graphTags []string
	graphTagsSet := map[string]bool{}
	i := 0
	for i < len(args) {
		a := args[i]
		switch {
		case a == "--tag":
			if i+1 >= len(args) {
				exitf(4, "--tag needs a value")
			}
			raw := args[i+1]
			if raw == "" {
				exitf(4, "invalid --tag: %s", raw)
			}
			if !tagRe.MatchString(raw) {
				exitf(4, "invalid --tag: %s", raw)
			}
			if graphTagsSet[raw] {
				exitf(4, "duplicate --tag: %s", raw)
			}
			graphTagsSet[raw] = true
			graphTags = append(graphTags, raw)
			i += 2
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

	// F27: apply --tag filtering on the graph's closure. Unknown tag values
	// exit 3 (parallel to --only-step's unknown-name handling). The tag closure
	// is computed over the expanded graph using the same predecessor-walking
	// semantics as --only-step.
	if len(graphTags) > 0 {
		// Universe of declared tags.
		universe := map[string]bool{}
		for _, st := range eg.Steps {
			for _, t := range st.Tags {
				universe[t] = true
			}
		}
		for _, t := range graphTags {
			if !universe[t] {
				exitf(3, "unknown tag: %s", t)
			}
		}
		sel := map[string]bool{}
		for _, st := range eg.Steps {
			for _, t := range st.Tags {
				if graphTagsSet[t] {
					sel[st.Name] = true
					break
				}
			}
		}
		tagClosure := map[string]bool{}
		q := []string{}
		for n := range sel {
			tagClosure[n] = true
			q = append(q, n)
		}
		for len(q) > 0 {
			n := q[0]
			q = q[1:]
			for _, p := range preds[n] {
				if !tagClosure[p] {
					tagClosure[p] = true
					q = append(q, p)
				}
			}
		}
		// Intersect with existing included set.
		for n := range included {
			if !tagClosure[n] {
				delete(included, n)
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
	// F24: implicit dotted edges between lock-conflicting step pairs.
	{
		needsPair := map[string]bool{}
		for _, e := range edges {
			needsPair[e.from+"\x00"+e.to] = true
			needsPair[e.to+"\x00"+e.from] = true
		}
		type dotEdge struct{ from, to string }
		dotEdges := []dotEdge{}
		names := []string{}
		for _, st := range eg.Steps {
			if !included[st.Name] {
				continue
			}
			if len(st.LockReqs) == 0 {
				continue
			}
			names = append(names, st.Name)
		}
		sort.Strings(names)
		for i := 0; i < len(names); i++ {
			for j := i + 1; j < len(names); j++ {
				a := names[i]
				b := names[j]
				ai := eg.NameToIdx[a]
				bi := eg.NameToIdx[b]
				if !locksConflict(eg.Steps[ai].LockReqs, eg.Steps[bi].LockReqs, wf.LockByName) {
					continue
				}
				if needsPair[a+"\x00"+b] {
					continue
				}
				dotEdges = append(dotEdges, dotEdge{from: a, to: b})
			}
		}
		sort.Slice(dotEdges, func(i, j int) bool {
			if dotEdges[i].from != dotEdges[j].from {
				return dotEdges[i].from < dotEdges[j].from
			}
			return dotEdges[i].to < dotEdges[j].to
		})
		for _, e := range dotEdges {
			sb.WriteString("  \"")
			sb.WriteString(e.from)
			sb.WriteString("\" -> \"")
			sb.WriteString(e.to)
			sb.WriteString("\" [style=\"dotted\"];\n")
		}
	}
	sb.WriteString("}\n")
	os.Stdout.Write([]byte(sb.String()))
	os.Exit(0)
}

// ------------------------- F25 diff -------------------------

func cmdDiff(args []string) {
	// Parse: two positional run ids, optional --only-step / --skip-step.
	unsupported := map[string]bool{
		"--no-cache":        true,
		"--max-parallel":    true,
		"--slots":           true,
		"--resume":          true,
		"--dry-run":         true,
		"--param":           true,
		"--run-id":          true,
		"--format":       true,
		"--strict-warnings": true,
		// F27: --tag is rejected by flowr diff with its own message.
		"--tag": true,
	}
	positional := []string{}
	onlyStep := map[string]bool{}
	skipStep := map[string]bool{}
	i := 0
	for i < len(args) {
		a := args[i]
		if !strings.HasPrefix(a, "-") {
			positional = append(positional, a)
			i++
			continue
		}
		if unsupported[a] || strings.HasPrefix(a, "--no-cache=") || strings.HasPrefix(a, "--max-parallel=") ||
			strings.HasPrefix(a, "--slots=") || strings.HasPrefix(a, "--resume=") ||
			strings.HasPrefix(a, "--dry-run") || strings.HasPrefix(a, "--param=") ||
			strings.HasPrefix(a, "--run-id=") || strings.HasPrefix(a, "--format=") ||
			strings.HasPrefix(a, "--tag=") {
			base := a
			if idx := strings.Index(base, "="); idx >= 0 {
				base = base[:idx]
			}
			exitf(4, "unsupported flag for diff: %s", base)
		}
		switch a {
		case "--only-step":
			if i+1 >= len(args) {
				exitf(4, "--only-step requires a value")
			}
			onlyStep[args[i+1]] = true
			i += 2
		case "--skip-step":
			if i+1 >= len(args) {
				exitf(4, "--skip-step requires a value")
			}
			skipStep[args[i+1]] = true
			i += 2
		default:
			if strings.HasPrefix(a, "--only-step=") {
				onlyStep[strings.TrimPrefix(a, "--only-step=")] = true
				i++
				continue
			}
			if strings.HasPrefix(a, "--skip-step=") {
				skipStep[strings.TrimPrefix(a, "--skip-step=")] = true
				i++
				continue
			}
			exitf(4, "unsupported flag for diff: %s", a)
		}
	}
	if len(positional) != 2 {
		exitf(4, "flowr diff requires exactly two run ids")
	}
	idA := positional[0]
	idB := positional[1]
	// C3: validate both positional run-ids. The malformed-value message wins
	// over "requires two distinct run ids" even when the count is correct.
	if !validateRunID(idA) {
		exitf(4, "invalid --run-id: %s", idA)
	}
	if !validateRunID(idB) {
		exitf(4, "invalid --run-id: %s", idB)
	}
	if idA == idB {
		exitf(4, "flowr diff requires two distinct run ids")
	}

	type diffRun struct {
		rep      map[string]interface{}
		stepsMap map[string]map[string]interface{}
		preds    map[string][]string
		succs    map[string][]string
		known    map[string]bool
	}
	readRun := func(id string) (*diffRun, error) {
		dir := filepath.Join(".flowr", "runs", id)
		rb, err := os.ReadFile(filepath.Join(dir, "report.json"))
		if err != nil {
			return nil, err
		}
		snapPath := filepath.Join(dir, "workflow.yaml.snapshot")
		snapBytes, err := os.ReadFile(snapPath)
		if err != nil {
			return nil, err
		}
		var rep map[string]interface{}
		if err := json.Unmarshal(rb, &rep); err != nil {
			return nil, err
		}
		tmp, err := os.CreateTemp("", "flowr-diff-*.yaml")
		if err != nil {
			return nil, err
		}
		defer os.Remove(tmp.Name())
		if _, err := tmp.Write(snapBytes); err != nil {
			_ = tmp.Close()
			return nil, err
		}
		_ = tmp.Close()
		wf := parseWorkflow(tmp.Name())
		validateStepOutputRefs(wf)
		eg := expand(wf)
		an := analyze(eg)
		if len(an.issues) > 0 || len(an.cycles) > 0 {
			return nil, fmt.Errorf("invalid workflow snapshot")
		}
		stepsMap := map[string]map[string]interface{}{}
		if v, ok := rep["steps"].(map[string]interface{}); ok {
			for k, vv := range v {
				if m, ok := vv.(map[string]interface{}); ok {
					stepsMap[k] = m
				}
			}
		}
		preds := map[string][]string{}
		succs := map[string][]string{}
		known := map[string]bool{}
		for _, st := range eg.Steps {
			known[st.Name] = true
			if st.BaseName != "" {
				known[st.BaseName] = true
			}
			preds[st.Name] = append([]string(nil), st.Needs...)
			for _, d := range st.Needs {
				succs[d] = append(succs[d], st.Name)
			}
		}
		for name := range stepsMap {
			known[name] = true
			if idx := strings.Index(name, "["); idx > 0 {
				known[name[:idx]] = true
			}
		}
		return &diffRun{rep: rep, stepsMap: stepsMap, preds: preds, succs: succs, known: known}, nil
	}
	repA, errA := readRun(idA)
	repB, errB := readRun(idB)
	if errA != nil {
		exitf(5, "cannot read run: %s", idA)
	}
	if errB != nil {
		exitf(5, "cannot read run: %s", idB)
	}

	checkKnown := func(name string) {
		if repA.known[name] || repB.known[name] {
			return
		}
		exitf(3, "unknown step: %s", name)
	}
	for n := range onlyStep {
		checkKnown(n)
	}
	for n := range skipStep {
		checkKnown(n)
	}
	applyClosure := func(dr *diffRun, only, skip map[string]bool) map[string]bool {
		mapUserName := func(n string) []string {
			out := []string{}
			if _, ok := dr.stepsMap[n]; ok {
				out = append(out, n)
			}
			for name := range dr.stepsMap {
				if strings.HasPrefix(name, n+"[") {
					out = append(out, name)
				}
			}
			if len(out) > 0 {
				sort.Strings(out)
				return out
			}
			return nil
		}
		included := map[string]bool{}
		if len(only) > 0 {
			queue := []string{}
			for n := range only {
				for _, mapped := range mapUserName(n) {
					if !included[mapped] {
						included[mapped] = true
						queue = append(queue, mapped)
					}
				}
			}
			for len(queue) > 0 {
				n := queue[0]
				queue = queue[1:]
				for _, p := range dr.preds[n] {
					if !included[p] {
						included[p] = true
						queue = append(queue, p)
					}
				}
			}
		} else {
			for n := range dr.stepsMap {
				included[n] = true
			}
		}
		removed := map[string]bool{}
		queue := []string{}
		for n := range skip {
			for _, mapped := range mapUserName(n) {
				queue = append(queue, mapped)
			}
		}
		for len(queue) > 0 {
			n := queue[0]
			queue = queue[1:]
			if removed[n] {
				continue
			}
			removed[n] = true
			delete(included, n)
			for _, s := range dr.succs[n] {
				if !removed[s] {
					queue = append(queue, s)
				}
			}
		}
		return included
	}
	survA := applyClosure(repA, onlyStep, skipStep)
	survB := applyClosure(repB, onlyStep, skipStep)

	commonNames := []string{}
	onlyInA := []string{}
	onlyInB := []string{}
	for n := range survA {
		if survB[n] {
			commonNames = append(commonNames, n)
		} else {
			onlyInA = append(onlyInA, n)
		}
	}
	for n := range survB {
		if !survA[n] {
			onlyInB = append(onlyInB, n)
		}
	}
	sort.Strings(commonNames)
	sort.Strings(onlyInA)
	sort.Strings(onlyInB)

	diffField := func(a, b interface{}) map[string]interface{} {
		return map[string]interface{}{"a": a, "b": b}
	}
	// int getter with default 0
	toInt := func(v interface{}) int64 {
		switch x := v.(type) {
		case float64:
			return int64(x)
		case int64:
			return x
		case int:
			return int64(x)
		}
		return 0
	}
	stepsCommon := map[string]interface{}{}
	for _, name := range commonNames {
		ea := repA.stepsMap[name]
		eb := repB.stepsMap[name]
		durA := toInt(ea["duration_ms"])
		durB := toInt(eb["duration_ms"])
		ckA := ea["cache_key"]
		ckB := eb["cache_key"]
		ckChanged := false
		sa, _ := ckA.(string)
		sb, _ := ckB.(string)
		if sa != sb {
			ckChanged = true
		}
		// F27: tags per-step diff. Normalise missing/null to [] (older reports).
		normTags := func(v interface{}) []string {
			if arr, ok := v.([]interface{}); ok {
				out := []string{}
				for _, x := range arr {
					if s, ok := x.(string); ok {
						out = append(out, s)
					}
				}
				sort.Strings(out)
				return out
			}
			return []string{}
		}
		tagsA := normTags(ea["tags"])
		tagsB := normTags(eb["tags"])
		tagsChanged := false
		if len(tagsA) != len(tagsB) {
			tagsChanged = true
		} else {
			for i := range tagsA {
				if tagsA[i] != tagsB[i] {
					tagsChanged = true
					break
				}
			}
		}
		stepsCommon[name] = map[string]interface{}{
			"status":    diffField(ea["status"], eb["status"]),
			"exit_code": diffField(ea["exit_code"], eb["exit_code"]),
			"duration_ms": map[string]interface{}{
				"a": durA, "b": durB, "delta_ms": durB - durA,
			},
			"attempts": diffField(ea["attempts"], eb["attempts"]),
			"cache_key": map[string]interface{}{
				"a": ckA, "b": ckB, "changed": ckChanged,
			},
			"timed_out": diffField(ea["timed_out"], eb["timed_out"]),
			"error":     diffField(ea["error"], eb["error"]),
			"tags": map[string]interface{}{
				"a": tagsA, "b": tagsB, "changed": tagsChanged,
			},
		}
	}

	// Artifacts common + only
	artsA := map[string]map[string]interface{}{}
	artsB := map[string]map[string]interface{}{}
	for name, s := range repA.stepsMap {
		if !survA[name] {
			continue
		}
		if al, ok := s["artifacts"].([]interface{}); ok {
			for _, aa := range al {
				if m, ok := aa.(map[string]interface{}); ok {
					if nm, ok := m["name"].(string); ok {
						artsA[name+"::"+nm] = m
					}
				}
			}
		}
	}
	for name, s := range repB.stepsMap {
		if !survB[name] {
			continue
		}
		if al, ok := s["artifacts"].([]interface{}); ok {
			for _, aa := range al {
				if m, ok := aa.(map[string]interface{}); ok {
					if nm, ok := m["name"].(string); ok {
						artsB[name+"::"+nm] = m
					}
				}
			}
		}
	}
	artCommonNames := []string{}
	artOnlyA := []string{}
	artOnlyB := []string{}
	for k := range artsA {
		if _, ok := artsB[k]; ok {
			artCommonNames = append(artCommonNames, k)
		} else {
			artOnlyA = append(artOnlyA, k)
		}
	}
	for k := range artsB {
		if _, ok := artsA[k]; !ok {
			artOnlyB = append(artOnlyB, k)
		}
	}
	sort.Strings(artCommonNames)
	sort.Strings(artOnlyA)
	sort.Strings(artOnlyB)
	artCommonOut := map[string]interface{}{}
	for _, k := range artCommonNames {
		ma := artsA[k]
		mb := artsB[k]
		sza := toInt(ma["size"])
		szb := toInt(mb["size"])
		sha1, _ := ma["sha256"].(string)
		sha2, _ := mb["sha256"].(string)
		artCommonOut[k] = map[string]interface{}{
			"size":   map[string]interface{}{"a": sza, "b": szb, "changed": sza != szb},
			"sha256": map[string]interface{}{"a": ma["sha256"], "b": mb["sha256"], "changed": sha1 != sha2},
		}
	}

	// Params
	paramsA := map[string]string{}
	paramsB := map[string]string{}
	if m, ok := repA.rep["params"].(map[string]interface{}); ok {
		for k, v := range m {
			if s, ok := v.(string); ok {
				paramsA[k] = s
			}
		}
	}
	if m, ok := repB.rep["params"].(map[string]interface{}); ok {
		for k, v := range m {
			if s, ok := v.(string); ok {
				paramsB[k] = s
			}
		}
	}
	pOnlyA := map[string]interface{}{}
	pOnlyB := map[string]interface{}{}
	pChanged := map[string]interface{}{}
	for k, va := range paramsA {
		if vb, ok := paramsB[k]; ok {
			if va != vb {
				pChanged[k] = map[string]interface{}{"a": va, "b": vb}
			}
		} else {
			pOnlyA[k] = va
		}
	}
	for k, vb := range paramsB {
		if _, ok := paramsA[k]; !ok {
			pOnlyB[k] = vb
		}
	}

	// Secrets declared
	getSecrets := func(rep map[string]interface{}) []string {
		out := []string{}
		if m, ok := rep["secrets"].(map[string]interface{}); ok {
			if d, ok := m["declared"].([]interface{}); ok {
				for _, x := range d {
					if s, ok := x.(string); ok {
						out = append(out, s)
					}
				}
			}
		}
		sort.Strings(out)
		return out
	}

	// Summaries
	summaryIntDelta := func(a, b interface{}) map[string]interface{} {
		ai := toInt(a)
		bi := toInt(b)
		return map[string]interface{}{"a": ai, "b": bi, "delta": bi - ai}
	}
	getSubMap := func(rep map[string]interface{}, key string) map[string]interface{} {
		if m, ok := rep[key].(map[string]interface{}); ok {
			return m
		}
		return map[string]interface{}{}
	}
	csA := map[string]interface{}{"hits": toInt(repA.rep["cache_hits"]), "misses": toInt(repA.rep["cache_misses"])}
	csB := map[string]interface{}{"hits": toInt(repB.rep["cache_hits"]), "misses": toInt(repB.rep["cache_misses"])}
	cacheSummary := map[string]interface{}{
		"hits":   summaryIntDelta(csA["hits"], csB["hits"]),
		"misses": summaryIntDelta(csA["misses"], csB["misses"]),
	}
	tsA := getSubMap(repA.rep, "timeouts_summary")
	tsB := getSubMap(repB.rep, "timeouts_summary")
	timeoutsSum := map[string]interface{}{
		"total": summaryIntDelta(tsA["total"], tsB["total"]),
	}
	asA := getSubMap(repA.rep, "artifacts_summary")
	asB := getSubMap(repB.rep, "artifacts_summary")
	artifactsSum := map[string]interface{}{
		"collected":        summaryIntDelta(asA["collected"], asB["collected"]),
		"missing_required": summaryIntDelta(asA["missing_required"], asB["missing_required"]),
	}
	lsA := getSubMap(repA.rep, "locks_summary")
	lsB := getSubMap(repB.rep, "locks_summary")
	locksDeadlockedA := false
	locksDeadlockedB := false
	if b, ok := lsA["deadlocked"].(bool); ok {
		locksDeadlockedA = b
	}
	if b, ok := lsB["deadlocked"].(bool); ok {
		locksDeadlockedB = b
	}
	locksSum := map[string]interface{}{
		"acquisitions":  summaryIntDelta(lsA["acquisitions"], lsB["acquisitions"]),
		"total_wait_ms": summaryIntDelta(lsA["total_wait_ms"], lsB["total_wait_ms"]),
		"deadlocked":    map[string]interface{}{"a": locksDeadlockedA, "b": locksDeadlockedB},
	}

	totalDurA := toInt(repA.rep["total_duration_ms"])
	totalDurB := toInt(repB.rep["total_duration_ms"])

	// F27: tags_filter + tags_summary diff sections.
	getStrList := func(rep map[string]interface{}, path ...string) []string {
		var cur interface{} = rep
		for _, p := range path {
			m, ok := cur.(map[string]interface{})
			if !ok {
				return []string{}
			}
			cur = m[p]
		}
		arr, ok := cur.([]interface{})
		if !ok {
			return []string{}
		}
		out := []string{}
		for _, x := range arr {
			if s, ok := x.(string); ok {
				out = append(out, s)
			}
		}
		sort.Strings(out)
		return out
	}
	allStepNames := func(dr *diffRun) []string {
		out := []string{}
		for name := range dr.stepsMap {
			out = append(out, name)
		}
		sort.Strings(out)
		return out
	}
	getIntDefault := func(rep map[string]interface{}, path string, def int64) int64 {
		if m, ok := rep[path].(float64); ok {
			return int64(m)
		}
		if m, ok := rep[path].(int64); ok {
			return m
		}
		if m, ok := rep[path].(int); ok {
			return int64(m)
		}
		return def
	}
	tfSelA := getStrList(repA.rep, "tags_filter", "selected")
	tfSelB := getStrList(repB.rep, "tags_filter", "selected")
	tfCloA := getStrList(repA.rep, "tags_filter", "closure")
	tfCloB := getStrList(repB.rep, "tags_filter", "closure")
	if _, ok := repA.rep["tags_filter"].(map[string]interface{}); !ok {
		tfSelA = []string{}
		tfCloA = allStepNames(repA)
	}
	if _, ok := repB.rep["tags_filter"].(map[string]interface{}); !ok {
		tfSelB = []string{}
		tfCloB = allStepNames(repB)
	}
	tagsFilterDiff := map[string]interface{}{
		"selected": map[string]interface{}{"a": tfSelA, "b": tfSelB},
		"closure":  map[string]interface{}{"a": tfCloA, "b": tfCloB},
	}
	tsDeclA := getStrList(repA.rep, "tags_summary", "declared_tags")
	tsDeclB := getStrList(repB.rep, "tags_summary", "declared_tags")
	tsCountA := int64(0)
	tsCountB := int64(0)
	if m, ok := repA.rep["tags_summary"].(map[string]interface{}); ok {
		tsCountA = getIntDefault(m, "filter_skipped_count", 0)
	}
	if m, ok := repB.rep["tags_summary"].(map[string]interface{}); ok {
		tsCountB = getIntDefault(m, "filter_skipped_count", 0)
	}
	tagsSummaryDiff := map[string]interface{}{
		"declared_tags":       map[string]interface{}{"a": tsDeclA, "b": tsDeclB},
		"filter_skipped_count": map[string]interface{}{"a": tsCountA, "b": tsCountB, "delta": tsCountB - tsCountA},
	}
	// F28: budget_summary diff section.
	getSub := func(rep map[string]interface{}, key string) map[string]interface{} {
		if m, ok := rep[key].(map[string]interface{}); ok {
			return m
		}
		return map[string]interface{}{}
	}
	bsA := getSub(repA.rep, "budget_summary")
	bsB := getSub(repB.rep, "budget_summary")
	if _, ok := repA.rep["budget_summary"].(map[string]interface{}); !ok {
		bsA = map[string]interface{}{
			"wall_ms_used":    totalDurA,
			"wall_ms_limit":   int64(0),
			"retries_used":    int64(0),
			"retries_limit":   int64(0),
			"exceeded":        false,
			"exceeded_reason": nil,
		}
	}
	if _, ok := repB.rep["budget_summary"].(map[string]interface{}); !ok {
		bsB = map[string]interface{}{
			"wall_ms_used":    totalDurB,
			"wall_ms_limit":   int64(0),
			"retries_used":    int64(0),
			"retries_limit":   int64(0),
			"exceeded":        false,
			"exceeded_reason": nil,
		}
	}
	budgetSummaryDiff := map[string]interface{}{
		"wall_ms_used":    summaryIntDelta(bsA["wall_ms_used"], bsB["wall_ms_used"]),
		"wall_ms_limit":   summaryIntDelta(bsA["wall_ms_limit"], bsB["wall_ms_limit"]),
		"retries_used":    summaryIntDelta(bsA["retries_used"], bsB["retries_used"]),
		"retries_limit":   summaryIntDelta(bsA["retries_limit"], bsB["retries_limit"]),
		"exceeded":        map[string]interface{}{"a": bsA["exceeded"], "b": bsB["exceeded"]},
		"exceeded_reason": map[string]interface{}{"a": bsA["exceeded_reason"], "b": bsB["exceeded_reason"]},
	}

	out := map[string]interface{}{
		"run_a": idA,
		"run_b": idB,
		"status": map[string]interface{}{
			"a": repA.rep["status"],
			"b": repB.rep["status"],
		},
		"total_duration_ms": map[string]interface{}{
			"a":        totalDurA,
			"b":        totalDurB,
			"delta_ms": totalDurB - totalDurA,
		},
		"steps": map[string]interface{}{
			"common":    stepsCommon,
			"only_in_a": onlyInA,
			"only_in_b": onlyInB,
		},
		"artifacts": map[string]interface{}{
			"common":    artCommonOut,
			"only_in_a": artOnlyA,
			"only_in_b": artOnlyB,
		},
		"params": map[string]interface{}{
			"only_in_a": pOnlyA,
			"only_in_b": pOnlyB,
			"changed":   pChanged,
		},
		"secrets": map[string]interface{}{
			"declared": map[string]interface{}{
				"a": getSecrets(repA.rep),
				"b": getSecrets(repB.rep),
			},
		},
		"cache_summary":     cacheSummary,
		"timeouts_summary":  timeoutsSum,
		"artifacts_summary": artifactsSum,
		"locks_summary":     locksSum,
		"tags_filter":       tagsFilterDiff,
		"tags_summary":      tagsSummaryDiff,
		"budget_summary":    budgetSummaryDiff,
	}
	b, _ := json.MarshalIndent(out, "", "  ")
	b = append(b, '\n')
	os.Stdout.Write(b)
	os.Exit(0)
}

// ------------------------- F26 lint -------------------------

func cmdLint(args []string) {
	unsupported := map[string]bool{
		"--no-cache":     true,
		"--max-parallel": true,
		"--slots":        true,
		"--resume":       true,
		"--dry-run":      true,
		"--only-step":    true,
		"--skip-step":    true,
		"--run-id":       true,
		// F27: --tag is rejected by flowr lint.
		"--tag": true,
	}
	format := "json"
	strictWarn := false
	paramArgs := map[string]string{}
	paramOrder := []string{}
	positional := []string{}
	i := 0
	for i < len(args) {
		a := args[i]
		if !strings.HasPrefix(a, "-") {
			positional = append(positional, a)
			i++
			continue
		}
		base := a
		if idx := strings.Index(base, "="); idx >= 0 {
			base = base[:idx]
		}
		if unsupported[base] {
			exitf(4, "unsupported flag for lint: %s", base)
		}
		switch {
		case a == "--format":
			if i+1 >= len(args) {
				exitf(4, "--format requires a value")
			}
			format = args[i+1]
			i += 2
		case strings.HasPrefix(a, "--format="):
			format = strings.TrimPrefix(a, "--format=")
			i++
		case a == "--strict-warnings":
			strictWarn = true
			i++
		case a == "--param":
			if i+1 >= len(args) {
				exitf(4, "--param requires KEY=VAL")
			}
			kv := args[i+1]
			idx := strings.Index(kv, "=")
			if idx <= 0 {
				exitf(4, "invalid --param: %s", kv)
			}
			k := kv[:idx]
			v := kv[idx+1:]
			if !identRe.MatchString(k) {
				exitf(4, "invalid --param: %s", kv)
			}
			if strings.Contains(v, "\x00") {
				exitf(4, "--param value contains NUL: %s", k)
			}
			if _, dup := paramArgs[k]; dup {
				exitf(4, "duplicate --param key: %s", k)
			}
			if isBuiltinParamName(k) {
				exitf(4, "--param shadows builtin: %s", k)
			}
			paramArgs[k] = v
			paramOrder = append(paramOrder, k)
			i += 2
		case strings.HasPrefix(a, "--param="):
			kv := strings.TrimPrefix(a, "--param=")
			idx := strings.Index(kv, "=")
			if idx <= 0 {
				exitf(4, "invalid --param: %s", kv)
			}
			k := kv[:idx]
			v := kv[idx+1:]
			if !identRe.MatchString(k) {
				exitf(4, "invalid --param: %s", kv)
			}
			if strings.Contains(v, "\x00") {
				exitf(4, "--param value contains NUL: %s", k)
			}
			if _, dup := paramArgs[k]; dup {
				exitf(4, "duplicate --param key: %s", k)
			}
			if isBuiltinParamName(k) {
				exitf(4, "--param shadows builtin: %s", k)
			}
			paramArgs[k] = v
			paramOrder = append(paramOrder, k)
			i++
		default:
			exitf(4, "unsupported flag for lint: %s", base)
		}
	}
	if format != "json" && format != "text" {
		exitf(4, "invalid --format: %s", format)
	}
	if len(positional) != 1 {
		exitf(4, "flowr lint requires exactly one workflow argument")
	}
	wfPath := positional[0]
	absWF, err := filepath.Abs(wfPath)
	if err != nil {
		exitf(5, "cannot read workflow: %s", wfPath)
	}
	if _, err := os.Stat(absWF); err != nil {
		exitf(5, "cannot read workflow: %s", wfPath)
	}
	// install params so paramsResolver sees them.
	globalParams = map[string]string{}
	for k, v := range paramArgs {
		globalParams[k] = v
	}
	wf := parseWorkflow(absWF)
	for _, k := range paramOrder {
		for _, sec := range wf.SecretKeys {
			if sec == k {
				exitf(4, "--param shadows declared secret: %s", k)
			}
		}
	}
	validateStepOutputRefs(wf)
	eg := expand(wf)
	// F26: propagate analyze() exit codes (cycle → 2, unknown needs → 3) just like cmdRun.
	an := analyze(eg)
	if len(an.issues) > 0 {
		exitf(3, "unknown needs references present")
	}
	if len(an.cycles) > 0 {
		exitf(2, "workflow contains a cycle")
	}
	// Warnings (rule-id first, then step-name, workflow-level first per rule).
	type warning struct {
		Rule    string
		Step    string // empty for workflow-level
		Message string
	}
	var warns []warning
	addW := func(rule, step, msg string) {
		warns = append(warns, warning{Rule: rule, Step: step, Message: msg})
	}
	// Helper: sort step names deterministically.
	stepNames := []string{}
	for _, s := range wf.Steps {
		stepNames = append(stepNames, s.Name)
	}
	sort.Strings(stepNames)
	stepByName := map[string]*SrcStep{}
	for i := range wf.Steps {
		stepByName[wf.Steps[i].Name] = &wf.Steps[i]
	}

	// LINT001: scalar retries N>=1
	for _, n := range stepNames {
		s := stepByName[n]
		if !s.HasRetryBlk && s.Retries >= 1 {
			addW("LINT001", n, fmt.Sprintf("scalar retries: %d should migrate to retry: { count: %d }", s.Retries, s.Retries))
		}
	}
	// LINT002: inputs/outputs without needs and cmd/pipe has no ${} interpolation
	interpRe := regexp.MustCompile(`\$\{[^}]+\}`)
	for _, n := range stepNames {
		s := stepByName[n]
		if (len(s.Inputs) > 0 || len(s.Outputs) > 0) && len(s.Needs) == 0 {
			text := s.Cmd
			for _, p := range s.Pipe {
				text += "\n" + p
			}
			if !interpRe.MatchString(text) {
				addW("LINT002", n, "cache key depends only on literal cmd bytes")
			}
		}
	}
	// LINT003: timeout_ms in (0,100)
	for _, n := range stepNames {
		s := stepByName[n]
		if s.TimeoutMs > 0 && s.TimeoutMs < 100 {
			addW("LINT003", n, fmt.Sprintf("timeout_ms: %d is very small and may race process spawn", s.TimeoutMs))
		}
	}
	// LINT004: foreach items="${VAR}" where VAR not set
	for _, n := range stepNames {
		s := stepByName[n]
		if !s.HasForeach {
			continue
		}
		if s.Foreach.Kind != "env" {
			continue
		}
		vname := s.Foreach.EnvVar
		if _, ok := wf.Env[vname]; ok {
			continue
		}
		if _, ok := paramArgs[vname]; ok {
			continue
		}
		if _, ok := os.LookupEnv(vname); ok {
			continue
		}
		addW("LINT004", n, fmt.Sprintf("foreach items references undefined variable %s", vname))
	}
	// LINT005: shared on capacity-1 lock
	for _, n := range stepNames {
		s := stepByName[n]
		reqs := buildLockReqs(s)
		for _, r := range reqs {
			if r.Mode != "shared" {
				continue
			}
			decl := wf.LockByName[r.Name]
			if decl == nil {
				continue
			}
			if decl.Capacity <= 1 {
				addW("LINT005", n, fmt.Sprintf("shared request on lock %s has capacity %d", r.Name, decl.Capacity))
			}
		}
	}
	// LINT006: artifact required: true with same path as outputs
	for _, n := range stepNames {
		s := stepByName[n]
		outPaths := map[string]bool{}
		for _, o := range s.Outputs {
			outPaths[o] = true
		}
		for _, a := range s.Artifacts {
			if a.Required && outPaths[a.Path] {
				addW("LINT006", n, fmt.Sprintf("required artifact %q duplicates declared output path", a.Name))
			}
		}
	}
	// LINT007: declared secret never referenced
	secretRefRe := regexp.MustCompile(`\$\{secret\.([A-Za-z_][A-Za-z0-9_]*)\}`)
	usedSecrets := map[string]bool{}
	collect := func(text string) {
		for _, m := range secretRefRe.FindAllStringSubmatch(text, -1) {
			usedSecrets[m[1]] = true
		}
	}
	for _, s := range wf.Steps {
		collect(s.Cmd)
		for _, p := range s.Pipe {
			collect(p)
		}
		for _, v := range s.Env {
			collect(v)
		}
		collect(s.When)
	}
	for k, v := range wf.Env {
		_ = k
		collect(v)
	}
	unusedSecretNames := []string{}
	for _, sec := range wf.SecretKeys {
		if !usedSecrets[sec] {
			unusedSecretNames = append(unusedSecretNames, sec)
		}
	}
	sort.Strings(unusedSecretNames)
	for _, sec := range unusedSecretNames {
		addW("LINT007", "", fmt.Sprintf("declared secret unused: %s", sec))
	}
	// LINT008: interpolated cmd contains secret raw value substring
	// Secret values come from process env at lint time.
	for _, n := range stepNames {
		s := stepByName[n]
		builtins := map[string]string{
			"FLOWR_STEP": s.Name,
		}
		interpText := func(raw string) string {
			out, err := interpolate(raw, []func(string) (string, bool){
				func(n string) (string, bool) { v, ok := s.Env[n]; return v, ok },
				paramsResolver,
				func(n string) (string, bool) { v, ok := wf.Env[n]; return v, ok },
				func(n string) (string, bool) { v, ok := builtins[n]; return v, ok },
			})
			if err != nil {
				return raw
			}
			return out
		}
		full := interpText(s.Cmd)
		for _, p := range s.Pipe {
			full += "\n" + interpText(p)
		}
		for _, sec := range wf.SecretKeys {
			val, ok := os.LookupEnv(sec)
			if !ok || val == "" {
				continue
			}
			if strings.Contains(full, val) {
				addW("LINT008", n, fmt.Sprintf("secret value of %s appears verbatim in cmd text", sec))
			}
		}
	}
	// LINT009: matrix axis with exactly one value
	for _, n := range stepNames {
		s := stepByName[n]
		if len(s.Matrix) == 0 {
			continue
		}
		axesCopy := append([]MatrixAxis(nil), s.Matrix...)
		sort.Slice(axesCopy, func(i, j int) bool { return axesCopy[i].Name < axesCopy[j].Name })
		for _, ax := range axesCopy {
			if len(ax.Values) == 1 {
				addW("LINT009", n, fmt.Sprintf("matrix axis %q has only one value", ax.Name))
			}
		}
	}
	// LINT010: declared lock unreferenced
	lockRefd := map[string]bool{}
	for _, s := range wf.Steps {
		for _, r := range buildLockReqs(&s) {
			lockRefd[r.Name] = true
		}
	}
	unrefLocks := []string{}
	for _, d := range wf.Locks {
		if !lockRefd[d.Name] {
			unrefLocks = append(unrefLocks, d.Name)
		}
	}
	sort.Strings(unrefLocks)
	for _, ln := range unrefLocks {
		addW("LINT010", "", fmt.Sprintf("declared lock unused: %s", ln))
	}

	// LINT011 (F27): step declares a tag that no other step carries.
	// Per-step warning. Count total steps carrying each tag; warn on singletons.
	tagCount := map[string]int{}
	for _, s := range wf.Steps {
		seen := map[string]bool{}
		for _, t := range s.Tags {
			if seen[t] {
				continue
			}
			seen[t] = true
			tagCount[t]++
		}
	}
	for _, n := range stepNames {
		s := stepByName[n]
		if len(s.Tags) == 0 {
			continue
		}
		singles := []string{}
		for _, t := range s.Tags {
			if tagCount[t] == 1 {
				singles = append(singles, t)
			}
		}
		sort.Strings(singles)
		singles = dedupStrings(singles)
		for _, t := range singles {
			addW("LINT011", n, fmt.Sprintf("tag %q is unique to this step", t))
		}
	}
	// LINT012 (F27): all step tag sets pairwise disjoint (workflow-level).
	// Emit once when no tag is shared by two or more steps AND at least one
	// step declares a tag. (A disjoint-tag layout often means tags are being
	// used as step-uid aliases rather than categorisation labels.)
	allDisjoint := true
	for _, cnt := range tagCount {
		if cnt >= 2 {
			allDisjoint = false
			break
		}
	}
	if allDisjoint && len(tagCount) > 0 {
		addW("LINT012", "", "all step tag sets are pairwise disjoint")
	}
	// LINT013 (F28): sum of per-step timeout_ms exceeds budget.wall_ms
	// (workflow-level, emit once). Only when budget.wall_ms > 0.
	if wf.HasBudget && wf.BudgetWallMs > 0 {
		var sumTO int64
		for _, s := range wf.Steps {
			sumTO += int64(s.TimeoutMs)
		}
		if sumTO > int64(wf.BudgetWallMs) {
			addW("LINT013", "", fmt.Sprintf("sum of per-step timeout_ms (%d) exceeds budget.wall_ms (%d)", sumTO, wf.BudgetWallMs))
		}
	}

	// Sort warnings: rule asc, within rule: workflow-level (step=="") first, then by step asc.
	sort.SliceStable(warns, func(i, j int) bool {
		if warns[i].Rule != warns[j].Rule {
			return warns[i].Rule < warns[j].Rule
		}
		if (warns[i].Step == "") != (warns[j].Step == "") {
			return warns[i].Step == ""
		}
		return warns[i].Step < warns[j].Step
	})

	rulesChecked := []string{"LINT001", "LINT002", "LINT003", "LINT004", "LINT005", "LINT006", "LINT007", "LINT008", "LINT009", "LINT010", "LINT011", "LINT012", "LINT013"}

	if format == "json" {
		warnsOut := []map[string]interface{}{}
		for _, w := range warns {
			var step interface{}
			if w.Step == "" {
				step = nil
			} else {
				step = w.Step
			}
			warnsOut = append(warnsOut, map[string]interface{}{
				"rule":     w.Rule,
				"severity": "warning",
				"step":     step,
				"message":  w.Message,
			})
		}
		out := map[string]interface{}{
			"workflow_file": absWF,
			"rules_checked": rulesChecked,
			"warnings":      warnsOut,
			"summary":       map[string]interface{}{"warnings": len(warns), "errors": 0},
		}
		b, _ := json.MarshalIndent(out, "", "  ")
		b = append(b, '\n')
		os.Stdout.Write(b)
	} else {
		// text format
		var sb strings.Builder
		for _, w := range warns {
			stepTok := "-"
			if w.Step != "" {
				stepTok = w.Step
			}
			sb.WriteString(w.Rule)
			sb.WriteString(":")
			sb.WriteString(stepTok)
			sb.WriteString(" ")
			sb.WriteString(w.Message)
			sb.WriteString("\n")
		}
		sb.WriteString("\n")
		sb.WriteString(fmt.Sprintf("summary: warnings=%d\n", len(warns)))
		os.Stdout.Write([]byte(sb.String()))
	}

	if strictWarn && len(warns) > 0 {
		os.Exit(7)
	}
	os.Exit(0)
}

// ------------------------- main -------------------------

func main() {
	if len(os.Args) < 2 {
		exitf(4, "usage: flowr <run|inspect|replay|cache|graph|diff|lint> ...")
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
	case "diff":
		cmdDiff(os.Args[2:])
	case "lint":
		cmdLint(os.Args[2:])
	default:
		exitf(4, "unknown subcommand: %s", os.Args[1])
	}
}
GO_EOF

cd /app
go build -o /usr/local/bin/flowr ./cmd/flowr
echo "flowr built at /usr/local/bin/flowr"
