#!/bin/bash
set -e

cat > /app/main.go << 'GOEOF'
package main

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// ========== Types ==========

type Manifest struct {
	StoreRoot string              `json:"store_root"`
	Targets   []Target            `json:"targets"`
	Profiles  map[string]*Profile `json:"profiles,omitempty"`
}

type Target struct {
	Name       string   `json:"name"`
	Sources    []string `json:"sources"`
	Compiler   string   `json:"compiler"`
	Flags      []string `json:"flags"`
	Output     string   `json:"output"`
	Deps       []string `json:"deps"`
	EnvCapture []string `json:"env_capture"`
}

type Profile struct {
	Compiler         string   `json:"compiler,omitempty"`
	FlagsAppend      []string `json:"flags_append,omitempty"`
	FlagsRemove      []string `json:"flags_remove,omitempty"`
	EnvCaptureAppend []string `json:"env_capture_append,omitempty"`
}

type BuildResult struct {
	Name        string `json:"name"`
	Fingerprint string `json:"fingerprint"`
	OutputHash  string `json:"output_hash"`
	Cached      bool   `json:"cached"`
}

type BuildSummary struct {
	Targets   []BuildResult `json:"targets"`
	StoreRoot string        `json:"store_root"`
}

type VerifyResult struct {
	Reproducible bool           `json:"reproducible"`
	Targets      []VerifyTarget `json:"targets"`
}

type VerifyTarget struct {
	Name         string `json:"name"`
	FirstHash    string `json:"first_hash"`
	SecondHash   string `json:"second_hash"`
	Reproducible bool   `json:"reproducible"`
}

type InspectResult struct {
	Targets    []InspectTarget `json:"targets"`
	BuildOrder []string        `json:"build_order"`
}

type InspectTarget struct {
	Name           string   `json:"name"`
	Sources        []string `json:"sources"`
	Deps           []string `json:"deps"`
	TransitiveDeps []string `json:"transitive_deps"`
	Fingerprint    string   `json:"fingerprint"`
}

type AuditResult struct {
	Matches bool          `json:"matches"`
	Targets []AuditTarget `json:"targets"`
}

type AuditTarget struct {
	Name                string `json:"name"`
	BaselineFingerprint string `json:"baseline_fingerprint"`
	CurrentFingerprint  string `json:"current_fingerprint"`
	FingerprintMatch    bool   `json:"fingerprint_match"`
	BaselineOutputHash  string `json:"baseline_output_hash"`
	CurrentOutputHash   string `json:"current_output_hash"`
	OutputMatch         bool   `json:"output_match"`
}

type GCResult struct {
	Removed    int   `json:"removed"`
	Retained   int   `json:"retained"`
	FreedBytes int64 `json:"freed_bytes"`
}

type Baseline struct {
	Targets map[string]BaselineEntry `json:"targets"`
}

type BaselineEntry struct {
	Fingerprint string `json:"fingerprint"`
	OutputHash  string `json:"output_hash"`
}

type StoreMetadata struct {
	Name           string   `json:"name"`
	Fingerprint    string   `json:"fingerprint"`
	OutputHash     string   `json:"output_hash"`
	Compiler       string   `json:"compiler"`
	Flags          []string `json:"flags"`
	Sources        []string `json:"sources"`
	BuildTimestamp string   `json:"build_timestamp"`
}

// ========== Round 2 Types ==========

type LockFile struct {
	Version int                  `json:"version"`
	Created string               `json:"created"`
	Profile string               `json:"profile,omitempty"`
	Targets map[string]LockEntry `json:"targets"`
}

type LockEntry struct {
	Fingerprint     string            `json:"fingerprint"`
	OutputHash      string            `json:"output_hash"`
	SourceHashes    map[string]string `json:"source_hashes"`
	DepFingerprints map[string]string `json:"dep_fingerprints"`
	EnvValues       map[string]string `json:"env_values"`
	Compiler        string            `json:"compiler"`
	Flags           []string          `json:"flags"`
}

type CheckResult struct {
	AllMatch bool          `json:"all_match"`
	Targets  []CheckTarget `json:"targets"`
}

type CheckTarget struct {
	Name             string   `json:"name"`
	FingerprintMatch bool     `json:"fingerprint_match"`
	OutputMatch      bool     `json:"output_match"`
	ChangeReasons    []string `json:"change_reasons"`
	ImpactedBy       []string `json:"impacted_by"`
}

type LockDiffResult struct {
	Added     []string          `json:"added"`
	Removed   []string          `json:"removed"`
	Changed   []LockDiffChanged `json:"changed"`
	Unchanged []string          `json:"unchanged"`
}

type LockDiffChanged struct {
	Name       string   `json:"name"`
	Reasons    []string `json:"reasons"`
	ImpactedBy []string `json:"impacted_by"`
}

// ========== Helpers ==========

func fatalf(format string, args ...interface{}) {
	fmt.Fprintf(os.Stderr, format+"\n", args...)
	os.Exit(1)
}

// RawManifest for two-pass manifest loading with profile validation
type RawManifest struct {
	StoreRoot string          `json:"store_root"`
	Targets   []Target        `json:"targets"`
	Profiles  json.RawMessage `json:"profiles,omitempty"`
}

func loadManifest(path string) (*Manifest, string, error) {
	absPath, err := filepath.Abs(path)
	if err != nil {
		return nil, "", fmt.Errorf("manifest not found: %s", path)
	}
	data, err := os.ReadFile(absPath)
	if err != nil {
		return nil, "", fmt.Errorf("manifest not found: %s", path)
	}

	// First pass: unmarshal with raw profiles
	var raw RawManifest
	if err := json.Unmarshal(data, &raw); err != nil {
		return nil, "", fmt.Errorf("invalid manifest: %s", err)
	}

	m := &Manifest{
		StoreRoot: raw.StoreRoot,
		Targets:   raw.Targets,
	}

	// Validate and parse profiles if present
	if len(raw.Profiles) > 0 && string(raw.Profiles) != "null" {
		// Check that profiles is an object
		var profilesMap map[string]json.RawMessage
		if err := json.Unmarshal(raw.Profiles, &profilesMap); err != nil {
			return nil, "", fmt.Errorf("invalid manifest: profiles must be an object")
		}

		m.Profiles = make(map[string]*Profile)
		for pname, rawProfile := range profilesMap {
			// Check that each profile is an object
			var profileFields map[string]json.RawMessage
			if err := json.Unmarshal(rawProfile, &profileFields); err != nil {
				return nil, "", fmt.Errorf("invalid manifest: profile '%s' must be an object", pname)
			}

			// Validate individual field types
			if rawField, ok := profileFields["compiler"]; ok {
				var s string
				if err := json.Unmarshal(rawField, &s); err != nil {
					return nil, "", fmt.Errorf("invalid manifest: profile '%s' compiler must be a string", pname)
				}
			}
			if rawField, ok := profileFields["flags_append"]; ok {
				var arr []interface{}
				if err := json.Unmarshal(rawField, &arr); err != nil {
					return nil, "", fmt.Errorf("invalid manifest: profile '%s' flags_append must be an array", pname)
				}
			}
			if rawField, ok := profileFields["flags_remove"]; ok {
				var arr []interface{}
				if err := json.Unmarshal(rawField, &arr); err != nil {
					return nil, "", fmt.Errorf("invalid manifest: profile '%s' flags_remove must be an array", pname)
				}
			}
			if rawField, ok := profileFields["env_capture_append"]; ok {
				var arr []interface{}
				if err := json.Unmarshal(rawField, &arr); err != nil {
					return nil, "", fmt.Errorf("invalid manifest: profile '%s' env_capture_append must be an array", pname)
				}
			}

			// Now unmarshal the profile properly
			var p Profile
			if err := json.Unmarshal(rawProfile, &p); err != nil {
				return nil, "", fmt.Errorf("invalid manifest: profile '%s' is invalid: %s", pname, err)
			}
			m.Profiles[pname] = &p
		}
	}

	return m, filepath.Dir(absPath), nil
}

func validateManifest(m *Manifest, baseDir string) error {
	names := make(map[string]bool)
	for _, t := range m.Targets {
		if names[t.Name] {
			return fmt.Errorf("duplicate target name: '%s'", t.Name)
		}
		names[t.Name] = true
	}
	for _, t := range m.Targets {
		for _, d := range t.Deps {
			if !names[d] {
				return fmt.Errorf("target '%s' depends on unknown target '%s'", t.Name, d)
			}
		}
	}
	for _, t := range m.Targets {
		for _, src := range t.Sources {
			srcPath := filepath.Join(baseDir, src)
			if _, err := os.Stat(srcPath); os.IsNotExist(err) {
				return fmt.Errorf("source file not found: %s (target '%s')", src, t.Name)
			}
		}
	}
	return nil
}

func resolveStoreRoot(storeRoot, baseDir string) string {
	if filepath.IsAbs(storeRoot) {
		return storeRoot
	}
	abs, _ := filepath.Abs(filepath.Join(baseDir, storeRoot))
	return abs
}

// ========== Profile Application ==========

func applyProfile(target *Target, profile *Profile) {
	// Override compiler if profile has one
	if profile.Compiler != "" {
		target.Compiler = profile.Compiler
	}

	// Remove flags matching flags_remove, then append flags_append
	if len(profile.FlagsRemove) > 0 {
		removeSet := make(map[string]bool)
		for _, f := range profile.FlagsRemove {
			removeSet[f] = true
		}
		var newFlags []string
		for _, f := range target.Flags {
			if !removeSet[f] {
				newFlags = append(newFlags, f)
			}
		}
		target.Flags = newFlags
	}
	if len(profile.FlagsAppend) > 0 {
		target.Flags = append(target.Flags, profile.FlagsAppend...)
	}

	// Union env_capture with env_capture_append (target entries first, then profile entries skipping duplicates)
	if len(profile.EnvCaptureAppend) > 0 {
		existing := make(map[string]bool)
		for _, e := range target.EnvCapture {
			existing[e] = true
		}
		for _, e := range profile.EnvCaptureAppend {
			if !existing[e] {
				target.EnvCapture = append(target.EnvCapture, e)
				existing[e] = true
			}
		}
	}
}

// ========== Graph ==========

func detectCycle(targets []Target) []string {
	adj := make(map[string][]string)
	for _, t := range targets {
		adj[t.Name] = t.Deps
	}
	const (
		white = 0
		gray  = 1
		black = 2
	)
	color := make(map[string]int)
	var stack []string
	var dfs func(node string) []string
	dfs = func(node string) []string {
		color[node] = gray
		stack = append(stack, node)
		deps := make([]string, len(adj[node]))
		copy(deps, adj[node])
		sort.Strings(deps)
		for _, dep := range deps {
			if color[dep] == gray {
				start := -1
				for i, s := range stack {
					if s == dep {
						start = i
						break
					}
				}
				cycle := make([]string, len(stack)-start)
				copy(cycle, stack[start:])
				cycle = append(cycle, dep)
				return cycle
			}
			if color[dep] == white {
				if c := dfs(dep); c != nil {
					return c
				}
			}
		}
		stack = stack[:len(stack)-1]
		color[node] = black
		return nil
	}
	names := make([]string, 0, len(targets))
	for _, t := range targets {
		names = append(names, t.Name)
	}
	sort.Strings(names)
	for _, name := range names {
		if color[name] == white {
			if c := dfs(name); c != nil {
				return c
			}
		}
	}
	return nil
}

func topoSort(targets []Target) ([]string, error) {
	if cycle := detectCycle(targets); cycle != nil {
		return nil, fmt.Errorf("dependency cycle detected: %s", strings.Join(cycle, " -> "))
	}
	inDeg := make(map[string]int)
	dependents := make(map[string][]string)
	for _, t := range targets {
		if _, ok := inDeg[t.Name]; !ok {
			inDeg[t.Name] = 0
		}
		for _, dep := range t.Deps {
			dependents[dep] = append(dependents[dep], t.Name)
			inDeg[t.Name]++
		}
	}
	var queue []string
	for _, t := range targets {
		if inDeg[t.Name] == 0 {
			queue = append(queue, t.Name)
		}
	}
	sort.Strings(queue)
	var order []string
	for len(queue) > 0 {
		sort.Strings(queue)
		node := queue[0]
		queue = queue[1:]
		order = append(order, node)
		for _, dep := range dependents[node] {
			inDeg[dep]--
			if inDeg[dep] == 0 {
				queue = append(queue, dep)
			}
		}
	}
	return order, nil
}

func transitiveDeps(targets []Target, name string) []string {
	adj := make(map[string][]string)
	for _, t := range targets {
		adj[t.Name] = t.Deps
	}
	visited := make(map[string]bool)
	var collect func(n string)
	collect = func(n string) {
		for _, dep := range adj[n] {
			if !visited[dep] {
				visited[dep] = true
				collect(dep)
			}
		}
	}
	collect(name)
	result := make([]string, 0, len(visited))
	for dep := range visited {
		result = append(result, dep)
	}
	sort.Strings(result)
	return result
}

// Compute transitive deps from a lockfile's dep_fingerprints structure
func transitiveDepsFromLockfile(lf *LockFile, name string) []string {
	visited := make(map[string]bool)
	var collect func(n string)
	collect = func(n string) {
		entry, ok := lf.Targets[n]
		if !ok {
			return
		}
		for dep := range entry.DepFingerprints {
			if !visited[dep] {
				visited[dep] = true
				collect(dep)
			}
		}
	}
	collect(name)
	result := make([]string, 0, len(visited))
	for dep := range visited {
		result = append(result, dep)
	}
	sort.Strings(result)
	return result
}

// ========== Fingerprint ==========
// R3 correction: flags are hashed in manifest order (NOT sorted)

func computeFingerprint(t *Target, baseDir string, depOutputHashes map[string][]byte) (string, error) {
	h := sha256.New()
	// Step 1: sources sorted alphabetically
	sources := make([]string, len(t.Sources))
	copy(sources, t.Sources)
	sort.Strings(sources)
	for _, src := range sources {
		data, err := os.ReadFile(filepath.Join(baseDir, src))
		if err != nil {
			return "", err
		}
		h.Write(data)
	}
	// Step 2: compiler
	h.Write([]byte(t.Compiler))
	// Step 3: flags in manifest order (R3 correction: no sorting)
	for _, f := range t.Flags {
		h.Write([]byte(f))
		h.Write([]byte{0x0A})
	}
	// Step 4: env_capture sorted
	envKeys := make([]string, len(t.EnvCapture))
	copy(envKeys, t.EnvCapture)
	sort.Strings(envKeys)
	for _, key := range envKeys {
		val := os.Getenv(key)
		h.Write([]byte(fmt.Sprintf("%s=%s\n", key, val)))
	}
	// Step 5: deps sorted
	deps := make([]string, len(t.Deps))
	copy(deps, t.Deps)
	sort.Strings(deps)
	for _, dep := range deps {
		hashBytes, ok := depOutputHashes[dep]
		if !ok {
			return "", fmt.Errorf("missing output hash for dep '%s'", dep)
		}
		h.Write(hashBytes)
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

func computeInspectFingerprint(t *Target, baseDir string) (string, error) {
	h := sha256.New()
	sources := make([]string, len(t.Sources))
	copy(sources, t.Sources)
	sort.Strings(sources)
	for _, src := range sources {
		data, err := os.ReadFile(filepath.Join(baseDir, src))
		if err != nil {
			return "", err
		}
		h.Write(data)
	}
	h.Write([]byte(t.Compiler))
	// R3 correction: flags in manifest order (no sorting)
	for _, f := range t.Flags {
		h.Write([]byte(f))
		h.Write([]byte{0x0A})
	}
	envKeys := make([]string, len(t.EnvCapture))
	copy(envKeys, t.EnvCapture)
	sort.Strings(envKeys)
	for _, key := range envKeys {
		val := os.Getenv(key)
		h.Write([]byte(fmt.Sprintf("%s=%s\n", key, val)))
	}
	deps := make([]string, len(t.Deps))
	copy(deps, t.Deps)
	sort.Strings(deps)
	zeroHash := make([]byte, 32)
	for range deps {
		h.Write(zeroHash)
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

func hashFile(path string) (string, []byte, error) {
	f, err := os.Open(path)
	if err != nil {
		return "", nil, err
	}
	defer f.Close()
	h := sha256.New()
	if _, err := io.Copy(h, f); err != nil {
		return "", nil, err
	}
	raw := h.Sum(nil)
	return hex.EncodeToString(raw), raw, nil
}

// ========== Store ==========

func storeArtifact(storeRoot, fingerprint, artifactPath string, meta StoreMetadata) error {
	dir := filepath.Join(storeRoot, "objects", fingerprint[:2], fingerprint)
	if err := os.MkdirAll(dir, 0755); err != nil {
		return err
	}
	src, err := os.Open(artifactPath)
	if err != nil {
		return err
	}
	defer src.Close()
	dst, err := os.Create(filepath.Join(dir, "artifact"))
	if err != nil {
		return err
	}
	defer dst.Close()
	if _, err := io.Copy(dst, src); err != nil {
		return err
	}
	metaData, err := json.Marshal(meta)
	if err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(dir, "metadata.json"), metaData, 0644)
}

func lookupStore(storeRoot, fingerprint string) (*StoreMetadata, error) {
	metaPath := filepath.Join(storeRoot, "objects", fingerprint[:2], fingerprint, "metadata.json")
	data, err := os.ReadFile(metaPath)
	if err != nil {
		return nil, err
	}
	var meta StoreMetadata
	if err := json.Unmarshal(data, &meta); err != nil {
		return nil, err
	}
	return &meta, nil
}

// ========== Build Logic ==========

func buildTargetCmd(t *Target, baseDir, scratchDir string) (string, error) {
	os.MkdirAll(scratchDir, 0755)
	outputPath := filepath.Join(scratchDir, t.Output)
	args := make([]string, 0, len(t.Flags)+2+len(t.Sources))
	args = append(args, t.Flags...)
	args = append(args, "-o", outputPath)
	for _, src := range t.Sources {
		args = append(args, filepath.Join(baseDir, src))
	}
	cmd := exec.Command(t.Compiler, args...)
	cmd.Dir = baseDir
	output, err := cmd.CombinedOutput()
	if err != nil {
		return "", fmt.Errorf("%s", strings.TrimSpace(string(output)))
	}
	return outputPath, nil
}

func copyFile(src, dst string) error {
	os.MkdirAll(filepath.Dir(dst), 0755)
	in, err := os.Open(src)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := os.Create(dst)
	if err != nil {
		return err
	}
	defer out.Close()
	_, err = io.Copy(out, in)
	return err
}

type buildContext struct {
	manifest    *Manifest
	baseDir     string
	storeRoot   string
	order       []string
	targetMap   map[string]*Target
	profileName string
}

func newBuildContext(manifestPath string, profileName string) (*buildContext, error) {
	m, baseDir, err := loadManifest(manifestPath)
	if err != nil {
		return nil, err
	}
	if err := validateManifest(m, baseDir); err != nil {
		return nil, err
	}

	// Apply profile if specified
	if profileName != "" {
		if m.Profiles == nil {
			return nil, fmt.Errorf("unknown profile: '%s'", profileName)
		}
		prof, ok := m.Profiles[profileName]
		if !ok {
			return nil, fmt.Errorf("unknown profile: '%s'", profileName)
		}
		for i := range m.Targets {
			applyProfile(&m.Targets[i], prof)
		}
	}

	order, err := topoSort(m.Targets)
	if err != nil {
		return nil, err
	}
	tmap := make(map[string]*Target)
	for i := range m.Targets {
		tmap[m.Targets[i].Name] = &m.Targets[i]
	}
	return &buildContext{
		manifest:    m,
		baseDir:     baseDir,
		storeRoot:   resolveStoreRoot(m.StoreRoot, baseDir),
		order:       order,
		targetMap:   tmap,
		profileName: profileName,
	}, nil
}

type builtTarget struct {
	fingerprint string
	outputHash  string
	cached      bool
}

func buildAllTargets(bc *buildContext) (map[string]builtTarget, map[string][]byte, error) {
	depOutputHashes := make(map[string][]byte)
	results := make(map[string]builtTarget)
	scratchDir, err := os.MkdirTemp("", "buildvault-scratch-")
	if err != nil {
		return nil, nil, err
	}
	defer os.RemoveAll(scratchDir)
	for _, name := range bc.order {
		t := bc.targetMap[name]
		fp, err := computeFingerprint(t, bc.baseDir, depOutputHashes)
		if err != nil {
			return nil, nil, err
		}
		meta, cacheErr := lookupStore(bc.storeRoot, fp)
		if cacheErr == nil && meta != nil {
			fmt.Fprintf(os.Stderr, "[cache hit] %s\n", name)
			hashBytes, _ := hex.DecodeString(meta.OutputHash)
			depOutputHashes[name] = hashBytes
			results[name] = builtTarget{fingerprint: fp, outputHash: meta.OutputHash, cached: true}
			continue
		}
		fmt.Fprintf(os.Stderr, "[building] %s\n", name)
		outputPath, err := buildTargetCmd(t, bc.baseDir, scratchDir)
		if err != nil {
			fmt.Fprintf(os.Stderr, "[failed] %s: %s\n", name, err)
			os.Exit(1)
		}
		outHashHex, outHashRaw, err := hashFile(outputPath)
		if err != nil {
			fatalf("error hashing output: %s", err)
		}
		depOutputHashes[name] = outHashRaw
		storeMeta := StoreMetadata{
			Name:           name,
			Fingerprint:    fp,
			OutputHash:     outHashHex,
			Compiler:       t.Compiler,
			Flags:          t.Flags,
			Sources:        t.Sources,
			BuildTimestamp:  time.Now().UTC().Format(time.RFC3339),
		}
		if err := storeArtifact(bc.storeRoot, fp, outputPath, storeMeta); err != nil {
			fatalf("error storing artifact: %s", err)
		}
		fmt.Fprintf(os.Stderr, "[stored] %s %s\n", name, fp)
		results[name] = builtTarget{fingerprint: fp, outputHash: outHashHex, cached: false}
	}
	return results, depOutputHashes, nil
}

// ========== Arg parsing helpers ==========

// parseProfileFlag extracts --profile <name> from args and returns (profileName, remainingArgs)
func parseProfileFlag(args []string) (string, []string) {
	var profileName string
	var remaining []string
	for i := 0; i < len(args); i++ {
		if args[i] == "--profile" && i+1 < len(args) {
			profileName = args[i+1]
			i++ // skip next
		} else {
			remaining = append(remaining, args[i])
		}
	}
	return profileName, remaining
}

// ========== Commands ==========

func cmdBuild(args []string) {
	profileName, args := parseProfileFlag(args)
	if len(args) < 1 {
		fatalf("usage: buildvault build <manifest_path>")
	}
	bc, err := newBuildContext(args[0], profileName)
	if err != nil {
		fatalf("error: %s", err)
	}
	built, _, err := buildAllTargets(bc)
	if err != nil {
		fatalf("error: %s", err)
	}
	var results []BuildResult
	for _, name := range bc.order {
		bt := built[name]
		results = append(results, BuildResult{
			Name: name, Fingerprint: bt.fingerprint, OutputHash: bt.outputHash, Cached: bt.cached,
		})
	}
	summary := BuildSummary{Targets: results, StoreRoot: bc.storeRoot}
	data, _ := json.Marshal(summary)
	fmt.Println(string(data))
}

func cmdVerify(args []string) {
	profileName, args := parseProfileFlag(args)
	if len(args) < 1 {
		fatalf("usage: buildvault verify <manifest_path>")
	}
	bc, err := newBuildContext(args[0], profileName)
	if err != nil {
		fatalf("error: %s", err)
	}
	buildInDir := func(tmpBase string) (map[string]string, error) {
		tmpDir, err := os.MkdirTemp("", tmpBase)
		if err != nil {
			return nil, err
		}
		defer os.RemoveAll(tmpDir)
		for _, t := range bc.manifest.Targets {
			for _, src := range t.Sources {
				srcPath := filepath.Join(bc.baseDir, src)
				dstPath := filepath.Join(tmpDir, src)
				if err := copyFile(srcPath, dstPath); err != nil {
					return nil, err
				}
			}
		}
		depOutputHashes := make(map[string][]byte)
		outputHashes := make(map[string]string)
		scratchDir, _ := os.MkdirTemp("", "buildvault-verify-scratch-")
		defer os.RemoveAll(scratchDir)
		for _, name := range bc.order {
			t := bc.targetMap[name]
			_, _ = computeFingerprint(t, tmpDir, depOutputHashes)
			outputPath, err := buildTargetCmd(t, tmpDir, scratchDir)
			if err != nil {
				return nil, fmt.Errorf("build failed for %s: %s", name, err)
			}
			outHashHex, outHashRaw, err := hashFile(outputPath)
			if err != nil {
				return nil, err
			}
			depOutputHashes[name] = outHashRaw
			outputHashes[name] = outHashHex
		}
		return outputHashes, nil
	}
	hashes1, err := buildInDir("buildvault-verify-1-")
	if err != nil {
		fatalf("error in first build: %s", err)
	}
	hashes2, err := buildInDir("buildvault-verify-2-")
	if err != nil {
		fatalf("error in second build: %s", err)
	}
	allReproducible := true
	var targets []VerifyTarget
	for _, name := range bc.order {
		h1, h2 := hashes1[name], hashes2[name]
		repro := h1 == h2
		if !repro {
			allReproducible = false
		}
		targets = append(targets, VerifyTarget{Name: name, FirstHash: h1, SecondHash: h2, Reproducible: repro})
	}
	result := VerifyResult{Reproducible: allReproducible, Targets: targets}
	data, _ := json.Marshal(result)
	fmt.Println(string(data))
}

func cmdInspect(args []string) {
	profileName, args := parseProfileFlag(args)
	if len(args) < 1 {
		fatalf("usage: buildvault inspect <manifest_path>")
	}
	bc, err := newBuildContext(args[0], profileName)
	if err != nil {
		fatalf("error: %s", err)
	}
	var targets []InspectTarget
	for _, name := range bc.order {
		t := bc.targetMap[name]
		td := transitiveDeps(bc.manifest.Targets, name)
		fp, err := computeInspectFingerprint(t, bc.baseDir)
		if err != nil {
			fatalf("error: %s", err)
		}
		deps := t.Deps
		if deps == nil { deps = []string{} }
		sources := t.Sources
		if sources == nil { sources = []string{} }
		if td == nil { td = []string{} }
		targets = append(targets, InspectTarget{
			Name: name, Sources: sources, Deps: deps, TransitiveDeps: td, Fingerprint: fp,
		})
	}
	result := InspectResult{Targets: targets, BuildOrder: bc.order}
	data, _ := json.Marshal(result)
	fmt.Println(string(data))
}

func cmdAudit(args []string) {
	profileName, remaining := parseProfileFlag(args)
	var manifestPath, baselinePath string
	for i := 0; i < len(remaining); i++ {
		if remaining[i] == "--baseline" && i+1 < len(remaining) {
			baselinePath = remaining[i+1]
			i++
		} else if manifestPath == "" {
			manifestPath = remaining[i]
		}
	}
	if manifestPath == "" || baselinePath == "" {
		fatalf("usage: buildvault audit <manifest_path> --baseline <baseline_path>")
	}
	bc, err := newBuildContext(manifestPath, profileName)
	if err != nil {
		fatalf("error: %s", err)
	}
	blData, err := os.ReadFile(baselinePath)
	if err != nil {
		fatalf("error: baseline not found: %s", baselinePath)
	}
	var baseline Baseline
	if err := json.Unmarshal(blData, &baseline); err != nil {
		fatalf("error: invalid baseline: %s", err)
	}
	built, _, err := buildAllTargets(bc)
	if err != nil {
		fatalf("error: %s", err)
	}
	allMatch := true
	var targets []AuditTarget
	for _, name := range bc.order {
		bt := built[name]
		bl, ok := baseline.Targets[name]
		blFP, blOH := "", ""
		fpMatch, ohMatch := false, false
		if ok {
			blFP, blOH = bl.Fingerprint, bl.OutputHash
			fpMatch = blFP == bt.fingerprint
			ohMatch = blOH == bt.outputHash
		}
		if !fpMatch || !ohMatch { allMatch = false }
		targets = append(targets, AuditTarget{
			Name: name, BaselineFingerprint: blFP, CurrentFingerprint: bt.fingerprint,
			FingerprintMatch: fpMatch, BaselineOutputHash: blOH,
			CurrentOutputHash: bt.outputHash, OutputMatch: ohMatch,
		})
	}
	result := AuditResult{Matches: allMatch, Targets: targets}
	data, _ := json.Marshal(result)
	fmt.Println(string(data))
}

func cmdGC(args []string) {
	profileName, remaining := parseProfileFlag(args)
	var manifestPath, storeRootArg string
	for i := 0; i < len(remaining); i++ {
		if remaining[i] == "--manifest" && i+1 < len(remaining) {
			manifestPath = remaining[i+1]
			i++
		} else if storeRootArg == "" {
			storeRootArg = remaining[i]
		}
	}
	if manifestPath == "" || storeRootArg == "" {
		fatalf("usage: buildvault gc --manifest <manifest_path> <store_root>")
	}
	bc, err := newBuildContext(manifestPath, profileName)
	if err != nil {
		fatalf("error: %s", err)
	}
	depOutputHashes := make(map[string][]byte)
	currentFPs := make(map[string]bool)
	scratchDir, _ := os.MkdirTemp("", "buildvault-gc-scratch-")
	defer os.RemoveAll(scratchDir)
	absStoreRoot, _ := filepath.Abs(storeRootArg)
	for _, name := range bc.order {
		t := bc.targetMap[name]
		fp, err := computeFingerprint(t, bc.baseDir, depOutputHashes)
		if err != nil {
			fatalf("error: %s", err)
		}
		currentFPs[fp] = true
		meta, cacheErr := lookupStore(absStoreRoot, fp)
		if cacheErr == nil && meta != nil {
			hashBytes, _ := hex.DecodeString(meta.OutputHash)
			depOutputHashes[name] = hashBytes
			continue
		}
		outputPath, err := buildTargetCmd(t, bc.baseDir, scratchDir)
		if err != nil {
			fatalf("error building %s: %s", name, err)
		}
		outHashHex, outHashRaw, err := hashFile(outputPath)
		if err != nil {
			fatalf("error: %s", err)
		}
		depOutputHashes[name] = outHashRaw
		storeMeta := StoreMetadata{
			Name: name, Fingerprint: fp, OutputHash: outHashHex,
			Compiler: t.Compiler, Flags: t.Flags, Sources: t.Sources,
			BuildTimestamp: time.Now().UTC().Format(time.RFC3339),
		}
		storeArtifact(absStoreRoot, fp, outputPath, storeMeta)
	}
	objectsDir := filepath.Join(absStoreRoot, "objects")
	var removed, retained int
	var freedBytes int64
	prefixDirs, err := os.ReadDir(objectsDir)
	if err != nil {
		result := GCResult{Removed: 0, Retained: 0, FreedBytes: 0}
		data, _ := json.Marshal(result)
		fmt.Println(string(data))
		return
	}
	for _, pdir := range prefixDirs {
		if !pdir.IsDir() { continue }
		fpDirs, err := os.ReadDir(filepath.Join(objectsDir, pdir.Name()))
		if err != nil { continue }
		for _, fpDir := range fpDirs {
			if !fpDir.IsDir() { continue }
			fp := fpDir.Name()
			if currentFPs[fp] {
				retained++
			} else {
				entryDir := filepath.Join(objectsDir, pdir.Name(), fp)
				size := dirSize(entryDir)
				freedBytes += size
				os.RemoveAll(entryDir)
				removed++
			}
		}
	}
	result := GCResult{Removed: removed, Retained: retained, FreedBytes: freedBytes}
	data, _ := json.Marshal(result)
	fmt.Println(string(data))
}

func dirSize(path string) int64 {
	var size int64
	filepath.Walk(path, func(_ string, info os.FileInfo, err error) error {
		if err == nil && !info.IsDir() { size += info.Size() }
		return nil
	})
	return size
}

// ========== Round 2 Commands ==========

func cmdLock(args []string) {
	profileName, remaining := parseProfileFlag(args)
	if len(remaining) < 1 {
		fatalf("usage: buildvault lock <manifest_path>")
	}
	bc, err := newBuildContext(remaining[0], profileName)
	if err != nil {
		fatalf("error: %s", err)
	}
	built, _, err := buildAllTargets(bc)
	if err != nil {
		fatalf("error: %s", err)
	}
	lockTargets := make(map[string]LockEntry)
	for _, name := range bc.order {
		t := bc.targetMap[name]
		bt := built[name]
		sourceHashes := make(map[string]string)
		for _, src := range t.Sources {
			srcPath := filepath.Join(bc.baseDir, src)
			h, _, err := hashFile(srcPath)
			if err != nil {
				fatalf("error hashing source: %s", err)
			}
			sourceHashes[src] = h
		}
		depFPs := make(map[string]string)
		for _, dep := range t.Deps {
			depFPs[dep] = built[dep].fingerprint
		}
		envVals := make(map[string]string)
		for _, key := range t.EnvCapture {
			envVals[key] = os.Getenv(key)
		}
		flags := t.Flags
		if flags == nil { flags = []string{} }
		lockTargets[name] = LockEntry{
			Fingerprint:     bt.fingerprint,
			OutputHash:      bt.outputHash,
			SourceHashes:    sourceHashes,
			DepFingerprints: depFPs,
			EnvValues:       envVals,
			Compiler:        t.Compiler,
			Flags:           flags,
		}
	}
	lockFile := LockFile{
		Version: 1,
		Created: time.Now().UTC().Format(time.RFC3339),
		Targets: lockTargets,
	}
	// R3: include profile name in lockfile if profile was used
	if profileName != "" {
		lockFile.Profile = profileName
	}
	data, _ := json.Marshal(lockFile)
	fmt.Println(string(data))
}

func loadLockfile(path string) (*LockFile, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("lockfile not found: %s", path)
	}
	var lf LockFile
	if err := json.Unmarshal(data, &lf); err != nil {
		return nil, fmt.Errorf("invalid lockfile: %s", err)
	}
	return &lf, nil
}

// Compare two entries and return sorted change reasons
func compareEntries(current, baseline LockEntry) []string {
	var reasons []string

	// compiler_changed
	if current.Compiler != baseline.Compiler {
		reasons = append(reasons, "compiler_changed")
	}

	// dep_changed
	depChanged := false
	allDeps := make(map[string]bool)
	for d := range current.DepFingerprints { allDeps[d] = true }
	for d := range baseline.DepFingerprints { allDeps[d] = true }
	for d := range allDeps {
		cf, cOk := current.DepFingerprints[d]
		bf, bOk := baseline.DepFingerprints[d]
		if !cOk || !bOk || cf != bf {
			depChanged = true
			break
		}
	}
	if depChanged {
		reasons = append(reasons, "dep_changed")
	}

	// env_changed
	envChanged := false
	allEnv := make(map[string]bool)
	for k := range current.EnvValues { allEnv[k] = true }
	for k := range baseline.EnvValues { allEnv[k] = true }
	for k := range allEnv {
		cv, cOk := current.EnvValues[k]
		bv, bOk := baseline.EnvValues[k]
		if !cOk || !bOk || cv != bv {
			envChanged = true
			break
		}
	}
	if envChanged {
		reasons = append(reasons, "env_changed")
	}

	// flags_changed
	flagsChanged := false
	if len(current.Flags) != len(baseline.Flags) {
		flagsChanged = true
	} else {
		for i := range current.Flags {
			if current.Flags[i] != baseline.Flags[i] {
				flagsChanged = true
				break
			}
		}
	}
	if flagsChanged {
		reasons = append(reasons, "flags_changed")
	}

	// source_changed
	srcChanged := false
	allSrc := make(map[string]bool)
	for s := range current.SourceHashes { allSrc[s] = true }
	for s := range baseline.SourceHashes { allSrc[s] = true }
	for s := range allSrc {
		ch, cOk := current.SourceHashes[s]
		bh, bOk := baseline.SourceHashes[s]
		if !cOk || !bOk || ch != bh {
			srcChanged = true
			break
		}
	}
	if srcChanged {
		reasons = append(reasons, "source_changed")
	}

	sort.Strings(reasons)
	return reasons
}

func cmdCheck(args []string) {
	profileName, remaining := parseProfileFlag(args)
	var manifestPath, lockfilePath string
	for i := 0; i < len(remaining); i++ {
		if remaining[i] == "--lockfile" && i+1 < len(remaining) {
			lockfilePath = remaining[i+1]
			i++
		} else if manifestPath == "" {
			manifestPath = remaining[i]
		}
	}
	if manifestPath == "" || lockfilePath == "" {
		fatalf("usage: buildvault check <manifest_path> --lockfile <lockfile_path>")
	}
	bc, err := newBuildContext(manifestPath, profileName)
	if err != nil {
		fatalf("error: %s", err)
	}
	lf, err := loadLockfile(lockfilePath)
	if err != nil {
		fatalf("error: %s", err)
	}
	built, _, err := buildAllTargets(bc)
	if err != nil {
		fatalf("error: %s", err)
	}

	// Build current lockfile-style entries for comparison
	currentEntries := make(map[string]LockEntry)
	for _, name := range bc.order {
		t := bc.targetMap[name]
		bt := built[name]
		sourceHashes := make(map[string]string)
		for _, src := range t.Sources {
			srcPath := filepath.Join(bc.baseDir, src)
			h, _, err := hashFile(srcPath)
			if err != nil { sourceHashes[src] = "" } else { sourceHashes[src] = h }
		}
		depFPs := make(map[string]string)
		for _, dep := range t.Deps { depFPs[dep] = built[dep].fingerprint }
		envVals := make(map[string]string)
		for _, key := range t.EnvCapture { envVals[key] = os.Getenv(key) }
		flags := t.Flags
		if flags == nil { flags = []string{} }
		currentEntries[name] = LockEntry{
			Fingerprint: bt.fingerprint, OutputHash: bt.outputHash,
			SourceHashes: sourceHashes, DepFingerprints: depFPs,
			EnvValues: envVals, Compiler: t.Compiler, Flags: flags,
		}
	}

	// Determine which targets have changed fingerprints (for impacted_by analysis)
	changedTargets := make(map[string]bool)
	for _, name := range bc.order {
		lfEntry, ok := lf.Targets[name]
		if !ok || currentEntries[name].Fingerprint != lfEntry.Fingerprint {
			changedTargets[name] = true
		}
	}

	allMatch := true
	var targets []CheckTarget
	for _, name := range bc.order {
		bt := built[name]
		lfEntry, ok := lf.Targets[name]

		fpMatch := false
		ohMatch := false
		var changeReasons []string
		var impactedBy []string

		if ok {
			fpMatch = bt.fingerprint == lfEntry.Fingerprint
			ohMatch = bt.outputHash == lfEntry.OutputHash
			if !fpMatch {
				changeReasons = compareEntries(currentEntries[name], lfEntry)
				// Compute impacted_by: transitive deps that have changed
				allTransDeps := transitiveDeps(bc.manifest.Targets, name)
				for _, dep := range allTransDeps {
					if changedTargets[dep] {
						impactedBy = append(impactedBy, dep)
					}
				}
				sort.Strings(impactedBy)
			}
		} else {
			// Target not in lockfile
			changeReasons = []string{"new_target"}
			// impacted_by: transitive deps also not in lockfile
			allTransDeps := transitiveDeps(bc.manifest.Targets, name)
			for _, dep := range allTransDeps {
				if _, inLF := lf.Targets[dep]; !inLF {
					impactedBy = append(impactedBy, dep)
				}
			}
			sort.Strings(impactedBy)
		}

		if !fpMatch || !ohMatch { allMatch = false }
		if changeReasons == nil { changeReasons = []string{} }
		if impactedBy == nil { impactedBy = []string{} }

		targets = append(targets, CheckTarget{
			Name: name, FingerprintMatch: fpMatch, OutputMatch: ohMatch,
			ChangeReasons: changeReasons, ImpactedBy: impactedBy,
		})
	}

	result := CheckResult{AllMatch: allMatch, Targets: targets}
	data, _ := json.Marshal(result)
	fmt.Println(string(data))
}

func cmdLockDiff(args []string) {
	// lock-diff does NOT accept --profile
	if len(args) < 2 {
		fatalf("usage: buildvault lock-diff <lockfile_a> <lockfile_b>")
	}
	lfA, err := loadLockfile(args[0])
	if err != nil {
		fatalf("error: %s", err)
	}
	lfB, err := loadLockfile(args[1])
	if err != nil {
		fatalf("error: %s", err)
	}

	allNames := make(map[string]bool)
	for n := range lfA.Targets { allNames[n] = true }
	for n := range lfB.Targets { allNames[n] = true }

	var added, removed, unchanged []string
	var changed []LockDiffChanged

	for n := range allNames {
		_, inA := lfA.Targets[n]
		_, inB := lfB.Targets[n]
		if inA && !inB {
			removed = append(removed, n)
		} else if !inA && inB {
			added = append(added, n)
		} else {
			entryA := lfA.Targets[n]
			entryB := lfB.Targets[n]
			if entryA.Fingerprint == entryB.Fingerprint {
				unchanged = append(unchanged, n)
			} else {
				reasons := compareEntries(entryB, entryA)
				// impacted_by: transitive deps (from B's dep structure) whose fingerprints differ
				transDeps := transitiveDepsFromLockfile(lfB, n)
				var impactedBy []string
				for _, dep := range transDeps {
					depA, okA := lfA.Targets[dep]
					depB, okB := lfB.Targets[dep]
					if !okA || !okB || depA.Fingerprint != depB.Fingerprint {
						impactedBy = append(impactedBy, dep)
					}
				}
				sort.Strings(impactedBy)
				if impactedBy == nil { impactedBy = []string{} }
				changed = append(changed, LockDiffChanged{Name: n, Reasons: reasons, ImpactedBy: impactedBy})
			}
		}
	}

	sort.Strings(added)
	sort.Strings(removed)
	sort.Strings(unchanged)
	sort.Slice(changed, func(i, j int) bool { return changed[i].Name < changed[j].Name })

	if added == nil { added = []string{} }
	if removed == nil { removed = []string{} }
	if unchanged == nil { unchanged = []string{} }
	if changed == nil { changed = []LockDiffChanged{} }

	result := LockDiffResult{Added: added, Removed: removed, Changed: changed, Unchanged: unchanged}
	data, _ := json.Marshal(result)
	fmt.Println(string(data))
}

// ========== Main ==========

func main() {
	if len(os.Args) < 2 {
		fatalf("usage: buildvault <command> [args...]")
	}
	switch os.Args[1] {
	case "build":
		cmdBuild(os.Args[2:])
	case "verify":
		cmdVerify(os.Args[2:])
	case "inspect":
		cmdInspect(os.Args[2:])
	case "audit":
		cmdAudit(os.Args[2:])
	case "gc":
		cmdGC(os.Args[2:])
	case "lock":
		cmdLock(os.Args[2:])
	case "check":
		cmdCheck(os.Args[2:])
	case "lock-diff":
		cmdLockDiff(os.Args[2:])
	default:
		fatalf("unknown command: %s", os.Args[1])
	}
}
GOEOF

cd /app && go build -o buildvault .
