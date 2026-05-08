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
	"syscall"
	"time"
)

// ========== Types ==========

type Manifest struct {
	StoreRoot string              `json:"store_root"`
	Targets   []Target            `json:"targets"`
	Profiles  map[string]*Profile `json:"profiles,omitempty"`
}

type Target struct {
	Name        string       `json:"name"`
	Sources     []string     `json:"sources"`
	Compiler    string       `json:"compiler"`
	Flags       []string     `json:"flags"`
	Output      string       `json:"output"`
	Deps        []string     `json:"deps"`
	EnvCapture  []string     `json:"env_capture"`
	Constraints *Constraints `json:"constraints,omitempty"`
	PreBuild    string       `json:"-"`
	PostBuild   string       `json:"-"`
}

type RawTarget struct {
	Name        string           `json:"name"`
	Sources     []string         `json:"sources"`
	Compiler    string           `json:"compiler"`
	Flags       []string         `json:"flags"`
	Output      string           `json:"output"`
	Deps        []string         `json:"deps"`
	EnvCapture  []string         `json:"env_capture"`
	Constraints *Constraints     `json:"constraints,omitempty"`
	PreBuild    *json.RawMessage `json:"pre_build,omitempty"`
	PostBuild   *json.RawMessage `json:"post_build,omitempty"`
}

type Constraints struct {
	RequireProfiles      []string `json:"require_profiles,omitempty"`
	IncompatibleProfiles []string `json:"incompatible_profiles,omitempty"`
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
	Reproducible      bool           `json:"reproducible"`
	FingerprintStable bool           `json:"fingerprint_stable"`
	Targets           []VerifyTarget `json:"targets"`
	ChainHash         string         `json:"chain_hash"`
}

type VerifyTarget struct {
	Name         string `json:"name"`
	CachedHash   string `json:"cached_hash"`
	FreshHash    string `json:"fresh_hash"`
	CachedSize   int64  `json:"cached_size"`
	FreshSize    int64  `json:"fresh_size"`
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
	Matches         bool          `json:"matches"`
	ChainHash       string        `json:"chain_hash"`
	ChainMatch      *bool         `json:"chain_match,omitempty"`
	ExtraInBaseline []ExtraTarget `json:"extra_in_baseline"`
	ExtraInCurrent  []ExtraTarget `json:"extra_in_current"`
	Targets         []AuditTarget `json:"targets"`
}

type ExtraTarget struct {
	Name        string `json:"name"`
	Fingerprint string `json:"fingerprint"`
	OutputHash  string `json:"output_hash"`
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
	ChainHash string                   `json:"chain_hash,omitempty"`
	Targets   map[string]BaselineEntry `json:"targets"`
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
	PreBuild        string            `json:"pre_build"`
	PostBuild       string            `json:"post_build"`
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

// ========== R5 Types ==========

type StatusResult struct {
	Targets        []StatusTarget `json:"targets"`
	TotalCached    int            `json:"total_cached"`
	TotalUncached  int            `json:"total_uncached"`
	StoreSizeBytes int64          `json:"store_size_bytes"`
}

type StatusTarget struct {
	Name         string `json:"name"`
	Fingerprint  string `json:"fingerprint"`
	Cached       bool   `json:"cached"`
	StaleEntries int    `json:"stale_entries"`
}

// ========== R6 Types ==========

type ExportManifestTarget struct {
	Name        string `json:"name"`
	Fingerprint string `json:"fingerprint"`
	OutputHash  string `json:"output_hash"`
	OutputFile  string `json:"output_file"`
}

type ExportManifest struct {
	Targets   []ExportManifestTarget `json:"targets"`
	ChainHash string                 `json:"chain_hash"`
	Profile   string                 `json:"profile,omitempty"`
}

type ExportOutput struct {
	Exported   int    `json:"exported"`
	TotalBytes int64  `json:"total_bytes"`
	OutputDir  string `json:"output_dir"`
}

// ========== R7 Types ==========

type PlanEntry struct {
	Name        string `json:"name"`
	Action      string `json:"action"`
	Reason      string `json:"reason"`
	Fingerprint string `json:"fingerprint"`
	DepsReady   bool   `json:"deps_ready"`
}

type PlanResult struct {
	Plan         []PlanEntry `json:"plan"`
	TotalBuild   int         `json:"total_build"`
	TotalCached  int         `json:"total_cached"`
	TotalTargets int         `json:"total_targets"`
}

// ========== Helpers ==========

func fatalf(format string, args ...interface{}) {
	fmt.Fprintf(os.Stderr, format+"\n", args...)
	os.Exit(1)
}

type RawManifest struct {
	StoreRoot string          `json:"store_root"`
	Targets   json.RawMessage `json:"targets"`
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

	var raw RawManifest
	if err := json.Unmarshal(data, &raw); err != nil {
		return nil, "", fmt.Errorf("invalid manifest: %s", err)
	}

	m := &Manifest{
		StoreRoot: raw.StoreRoot,
	}

	var rawTargets []RawTarget
	if err := json.Unmarshal(raw.Targets, &rawTargets); err != nil {
		return nil, "", fmt.Errorf("invalid manifest: %s", err)
	}

	for _, rt := range rawTargets {
		t := Target{
			Name:        rt.Name,
			Sources:     rt.Sources,
			Compiler:    rt.Compiler,
			Flags:       rt.Flags,
			Output:      rt.Output,
			Deps:        rt.Deps,
			EnvCapture:  rt.EnvCapture,
			Constraints: rt.Constraints,
		}
		if rt.PreBuild != nil {
			var s string
			if err := json.Unmarshal(*rt.PreBuild, &s); err != nil {
				return nil, "", fmt.Errorf("invalid manifest: pre_build must be a string")
			}
			t.PreBuild = s
		}
		if rt.PostBuild != nil {
			var s string
			if err := json.Unmarshal(*rt.PostBuild, &s); err != nil {
				return nil, "", fmt.Errorf("invalid manifest: post_build must be a string")
			}
			t.PostBuild = s
		}
		m.Targets = append(m.Targets, t)
	}

	if len(raw.Profiles) > 0 && string(raw.Profiles) != "null" {
		var profilesMap map[string]json.RawMessage
		if err := json.Unmarshal(raw.Profiles, &profilesMap); err != nil {
			return nil, "", fmt.Errorf("invalid manifest: profiles must be an object")
		}

		m.Profiles = make(map[string]*Profile)
		for pname, rawProfile := range profilesMap {
			var profileFields map[string]json.RawMessage
			if err := json.Unmarshal(rawProfile, &profileFields); err != nil {
				return nil, "", fmt.Errorf("invalid manifest: profile '%s' must be an object", pname)
			}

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
	if profile.Compiler != "" {
		target.Compiler = profile.Compiler
	}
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

// ========== Constraint Checking ==========

func checkConstraints(targetMap map[string]*Target, order []string, profileName string) error {
	for _, name := range order {
		t := targetMap[name]
		if t.Constraints == nil {
			continue
		}
		if len(t.Constraints.RequireProfiles) > 0 {
			found := false
			for _, rp := range t.Constraints.RequireProfiles {
				if rp == profileName {
					found = true
					break
				}
			}
			if !found {
				return fmt.Errorf("target '%s' requires profile: %s", t.Name, strings.Join(t.Constraints.RequireProfiles, ", "))
			}
		}
		if len(t.Constraints.IncompatibleProfiles) > 0 && profileName != "" {
			for _, ip := range t.Constraints.IncompatibleProfiles {
				if ip == profileName {
					return fmt.Errorf("target '%s' incompatible with profile: '%s'", t.Name, profileName)
				}
			}
		}
	}
	return nil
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

// ========== R5: Compute transitive dep closure for --targets ==========

func computeTargetClosure(targets []Target, names []string) map[string]bool {
	adj := make(map[string][]string)
	for _, t := range targets {
		adj[t.Name] = t.Deps
	}
	closure := make(map[string]bool)
	var collect func(n string)
	collect = func(n string) {
		if closure[n] {
			return
		}
		closure[n] = true
		for _, dep := range adj[n] {
			collect(dep)
		}
	}
	for _, n := range names {
		collect(n)
	}
	return closure
}

// ========== Fingerprint ==========

func computeFingerprint(t *Target, baseDir string, depOutputHashes map[string][]byte) (string, error) {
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
	for _, dep := range deps {
		hashBytes, ok := depOutputHashes[dep]
		if !ok {
			return "", fmt.Errorf("missing output hash for dep '%s'", dep)
		}
		h.Write(hashBytes)
	}
	// Step 6: pre_build string (UTF-8 bytes, empty string if absent)
	h.Write([]byte(t.PreBuild))
	// Step 7: post_build string (UTF-8 bytes, empty string if absent)
	h.Write([]byte(t.PostBuild))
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
	// Step 6: pre_build string
	h.Write([]byte(t.PreBuild))
	// Step 7: post_build string
	h.Write([]byte(t.PostBuild))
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

func fileSize(path string) (int64, error) {
	info, err := os.Stat(path)
	if err != nil {
		return 0, err
	}
	return info.Size(), nil
}

// ========== Store ==========

// R7: findExistingArtifactByOutputHash scans the store for an entry with matching output_hash
func findExistingArtifactByOutputHash(storeRoot, outputHash string) string {
	objectsDir := filepath.Join(storeRoot, "objects")
	prefixDirs, err := os.ReadDir(objectsDir)
	if err != nil {
		return ""
	}
	for _, pdir := range prefixDirs {
		if !pdir.IsDir() {
			continue
		}
		fpDirs, err := os.ReadDir(filepath.Join(objectsDir, pdir.Name()))
		if err != nil {
			continue
		}
		for _, fpDir := range fpDirs {
			if !fpDir.IsDir() {
				continue
			}
			metaPath := filepath.Join(objectsDir, pdir.Name(), fpDir.Name(), "metadata.json")
			metaData, err := os.ReadFile(metaPath)
			if err != nil {
				continue
			}
			var sm StoreMetadata
			if err := json.Unmarshal(metaData, &sm); err != nil {
				continue
			}
			if sm.OutputHash == outputHash {
				artPath := filepath.Join(objectsDir, pdir.Name(), fpDir.Name(), "artifact")
				if _, err := os.Stat(artPath); err == nil {
					return artPath
				}
			}
		}
	}
	return ""
}

func storeArtifact(storeRoot, fingerprint, artifactPath string, meta StoreMetadata) error {
	dir := filepath.Join(storeRoot, "objects", fingerprint[:2], fingerprint)
	if err := os.MkdirAll(dir, 0755); err != nil {
		return err
	}

	destArtPath := filepath.Join(dir, "artifact")

	// R7: Store deduplication - check if an existing entry has the same output_hash
	existingArtPath := findExistingArtifactByOutputHash(storeRoot, meta.OutputHash)
	if existingArtPath != "" {
		// Try hard link first
		err := os.Link(existingArtPath, destArtPath)
		if err != nil {
			// Fallback to copy
			if cpErr := copyFileRaw(artifactPath, destArtPath); cpErr != nil {
				return cpErr
			}
		}
	} else {
		// Normal copy
		src, err := os.Open(artifactPath)
		if err != nil {
			return err
		}
		defer src.Close()
		dst, err := os.Create(destArtPath)
		if err != nil {
			return err
		}
		defer dst.Close()
		if _, err := io.Copy(dst, src); err != nil {
			return err
		}
	}

	metaData, err := json.Marshal(meta)
	if err != nil {
		return err
	}
	return os.WriteFile(filepath.Join(dir, "metadata.json"), metaData, 0644)
}

func copyFileRaw(src, dst string) error {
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

func getArtifactPath(storeRoot, fingerprint string) string {
	return filepath.Join(storeRoot, "objects", fingerprint[:2], fingerprint, "artifact")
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

func runHook(hookCmd, hookName, targetName, baseDir string, extraEnv []string) {
	cmd := exec.Command("sh", "-c", hookCmd)
	cmd.Dir = baseDir
	if len(extraEnv) > 0 {
		cmd.Env = append(os.Environ(), extraEnv...)
	}
	cmd.Stdout = os.Stderr
	cmd.Stderr = os.Stderr
	err := cmd.Run()
	if err != nil {
		exitCode := 1
		if exitErr, ok := err.(*exec.ExitError); ok {
			exitCode = exitErr.ExitCode()
		}
		fmt.Fprintf(os.Stderr, "[hook failed] %s: %s exited with code %d\n", targetName, hookName, exitCode)
		os.Exit(1)
	}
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
	manifest     *Manifest
	baseDir      string
	storeRoot    string
	order        []string
	fullOrder    []string
	targetMap    map[string]*Target
	profileName  string
	targetFilter map[string]bool
}

func newBuildContext(manifestPath string, profileName string, targetNames []string) (*buildContext, error) {
	m, baseDir, err := loadManifest(manifestPath)
	if err != nil {
		return nil, err
	}
	if err := validateManifest(m, baseDir); err != nil {
		return nil, err
	}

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

	var targetFilter map[string]bool
	if len(targetNames) > 0 {
		for _, tn := range targetNames {
			if _, ok := tmap[tn]; !ok {
				return nil, fmt.Errorf("unknown target: '%s'", tn)
			}
		}
		targetFilter = computeTargetClosure(m.Targets, targetNames)
	}

	fullOrder := order
	var filteredOrder []string
	if targetFilter != nil {
		for _, name := range order {
			if targetFilter[name] {
				filteredOrder = append(filteredOrder, name)
			}
		}
	} else {
		filteredOrder = order
	}

	return &buildContext{
		manifest:     m,
		baseDir:      baseDir,
		storeRoot:    resolveStoreRoot(m.StoreRoot, baseDir),
		order:        filteredOrder,
		fullOrder:    fullOrder,
		targetMap:    tmap,
		profileName:  profileName,
		targetFilter: targetFilter,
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

		// Run pre_build hook
		if t.PreBuild != "" {
			runHook(t.PreBuild, "pre_build", name, bc.baseDir, nil)
		}

		outputPath, err := buildTargetCmd(t, bc.baseDir, scratchDir)
		if err != nil {
			fmt.Fprintf(os.Stderr, "[failed] %s: %s\n", name, err)
			os.Exit(1)
		}

		// Run post_build hook BEFORE storing
		if t.PostBuild != "" {
			absOutputPath, _ := filepath.Abs(outputPath)
			runHook(t.PostBuild, "post_build", name, bc.baseDir, []string{"OUTPUT=" + absOutputPath})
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
			BuildTimestamp: time.Now().UTC().Format(time.RFC3339),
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

func parseProfileFlag(args []string) (string, []string) {
	var profileName string
	var remaining []string
	for i := 0; i < len(args); i++ {
		if args[i] == "--profile" && i+1 < len(args) {
			profileName = args[i+1]
			i++
		} else {
			remaining = append(remaining, args[i])
		}
	}
	return profileName, remaining
}

func parseTargetsFlag(args []string) ([]string, []string) {
	var targets []string
	var remaining []string
	for i := 0; i < len(args); i++ {
		if args[i] == "--targets" && i+1 < len(args) {
			targets = strings.Split(args[i+1], ",")
			i++
		} else {
			remaining = append(remaining, args[i])
		}
	}
	return targets, remaining
}

func parseOutputDirFlag(args []string) (string, []string) {
	var outputDir string
	var remaining []string
	for i := 0; i < len(args); i++ {
		if args[i] == "--output-dir" && i+1 < len(args) {
			outputDir = args[i+1]
			i++
		} else {
			remaining = append(remaining, args[i])
		}
	}
	return outputDir, remaining
}

func checkBuildConstraints(bc *buildContext) error {
	return checkConstraints(bc.targetMap, bc.order, bc.profileName)
}

// ========== Chain Hash (R7 corrected) ==========

func computeChainHash(order []string, built map[string]builtTarget, profileName string) string {
	chainHasher := sha256.New()
	// R7: prepend profile name (or empty string) as first element
	chainHasher.Write([]byte(profileName))
	for _, name := range order {
		chainHasher.Write([]byte(built[name].fingerprint))
	}
	return hex.EncodeToString(chainHasher.Sum(nil))
}

// ========== Compare Entries (for check and lock-diff) ==========

func compareEntries(current, baseline LockEntry) []string {
	var reasons []string
	if current.Compiler != baseline.Compiler {
		reasons = append(reasons, "compiler_changed")
	}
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
	// R6: hooks_changed
	if current.PreBuild != baseline.PreBuild || current.PostBuild != baseline.PostBuild {
		reasons = append(reasons, "hooks_changed")
	}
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

// ========== Commands ==========

func cmdBuild(args []string) {
	profileName, args := parseProfileFlag(args)
	targetNames, args := parseTargetsFlag(args)
	if len(args) < 1 {
		fatalf("usage: buildvault build <manifest_path>")
	}
	bc, err := newBuildContext(args[0], profileName, targetNames)
	if err != nil {
		fatalf("error: %s", err)
	}
	if err := checkBuildConstraints(bc); err != nil {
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
	bc, err := newBuildContext(args[0], profileName, nil)
	if err != nil {
		fatalf("error: %s", err)
	}
	if err := checkBuildConstraints(bc); err != nil {
		fatalf("error: %s", err)
	}

	// Pass 1: build normally (using cache if available)
	builtCached, _, err := buildAllTargets(bc)
	if err != nil {
		fatalf("error in cached build: %s", err)
	}

	// Collect cached hashes, sizes, and fingerprints
	cachedHashes := make(map[string]string)
	cachedSizes := make(map[string]int64)
	cachedFingerprints := make(map[string]string)
	for _, name := range bc.order {
		cachedHashes[name] = builtCached[name].outputHash
		cachedFingerprints[name] = builtCached[name].fingerprint
		artPath := getArtifactPath(bc.storeRoot, builtCached[name].fingerprint)
		sz, err := fileSize(artPath)
		if err != nil {
			sz = 0
		}
		cachedSizes[name] = sz
	}

	// Clear the artifact store completely
	objectsDir := filepath.Join(bc.storeRoot, "objects")
	os.RemoveAll(objectsDir)

	fmt.Fprintf(os.Stderr, "[verify] rebuilding from clean state\n")

	// Pass 2: rebuild from scratch
	builtFresh, _, err := buildAllTargets(bc)
	if err != nil {
		fatalf("error in fresh build: %s", err)
	}

	freshHashes := make(map[string]string)
	freshSizes := make(map[string]int64)
	freshFingerprints := make(map[string]string)
	for _, name := range bc.order {
		freshHashes[name] = builtFresh[name].outputHash
		freshFingerprints[name] = builtFresh[name].fingerprint
		artPath := getArtifactPath(bc.storeRoot, builtFresh[name].fingerprint)
		sz, err := fileSize(artPath)
		if err != nil {
			sz = 0
		}
		freshSizes[name] = sz
	}

	// Compute fingerprint_stable
	fingerprintStable := true
	for _, name := range bc.order {
		if cachedFingerprints[name] != freshFingerprints[name] {
			fingerprintStable = false
			break
		}
	}

	// R7: Compute chain_hash from fresh build fingerprints with profile
	chainHasher := sha256.New()
	chainHasher.Write([]byte(bc.profileName))
	for _, name := range bc.order {
		chainHasher.Write([]byte(freshFingerprints[name]))
	}
	chainHash := hex.EncodeToString(chainHasher.Sum(nil))

	allReproducible := true
	var targets []VerifyTarget
	for _, name := range bc.order {
		ch := cachedHashes[name]
		fh := freshHashes[name]
		repro := ch == fh
		if !repro {
			allReproducible = false
		}
		targets = append(targets, VerifyTarget{
			Name:         name,
			CachedHash:   ch,
			FreshHash:    fh,
			CachedSize:   cachedSizes[name],
			FreshSize:    freshSizes[name],
			Reproducible: repro,
		})
	}
	result := VerifyResult{Reproducible: allReproducible, FingerprintStable: fingerprintStable, Targets: targets, ChainHash: chainHash}
	data, _ := json.Marshal(result)
	fmt.Println(string(data))
}

func cmdInspect(args []string) {
	profileName, args := parseProfileFlag(args)
	if len(args) < 1 {
		fatalf("usage: buildvault inspect <manifest_path>")
	}
	bc, err := newBuildContext(args[0], profileName, nil)
	if err != nil {
		fatalf("error: %s", err)
	}
	if err := checkBuildConstraints(bc); err != nil {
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
	bc, err := newBuildContext(manifestPath, profileName, nil)
	if err != nil {
		fatalf("error: %s", err)
	}
	if err := checkBuildConstraints(bc); err != nil {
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

	// R7: chain hash now includes profile name
	chainHash := computeChainHash(bc.order, built, bc.profileName)

	// Build set of current manifest target names
	currentNames := make(map[string]bool)
	for _, name := range bc.order {
		currentNames[name] = true
	}

	// Build set of baseline target names
	baselineNames := make(map[string]bool)
	for name := range baseline.Targets {
		baselineNames[name] = true
	}

	// Compute extra_in_baseline (objects with name/fingerprint/output_hash from baseline)
	var extraInBaseline []ExtraTarget
	for name, entry := range baseline.Targets {
		if !currentNames[name] {
			extraInBaseline = append(extraInBaseline, ExtraTarget{
				Name:        name,
				Fingerprint: entry.Fingerprint,
				OutputHash:  entry.OutputHash,
			})
		}
	}
	sort.Slice(extraInBaseline, func(i, j int) bool { return extraInBaseline[i].Name < extraInBaseline[j].Name })
	if extraInBaseline == nil {
		extraInBaseline = []ExtraTarget{}
	}

	// Compute extra_in_current (objects with name/fingerprint/output_hash from current build)
	var extraInCurrent []ExtraTarget
	for _, name := range bc.order {
		if !baselineNames[name] {
			bt := built[name]
			extraInCurrent = append(extraInCurrent, ExtraTarget{
				Name:        name,
				Fingerprint: bt.fingerprint,
				OutputHash:  bt.outputHash,
			})
		}
	}
	sort.Slice(extraInCurrent, func(i, j int) bool { return extraInCurrent[i].Name < extraInCurrent[j].Name })
	if extraInCurrent == nil {
		extraInCurrent = []ExtraTarget{}
	}

	// Only compare common targets
	allMatch := true
	var targets []AuditTarget
	for _, name := range bc.order {
		// Skip targets not in baseline (they go into extra_in_current)
		bl, ok := baseline.Targets[name]
		if !ok {
			continue
		}
		bt := built[name]
		blFP, blOH := bl.Fingerprint, bl.OutputHash
		fpMatch := blFP == bt.fingerprint
		ohMatch := blOH == bt.outputHash
		if !fpMatch || !ohMatch {
			allMatch = false
		}
		targets = append(targets, AuditTarget{
			Name:                name,
			BaselineFingerprint: blFP,
			CurrentFingerprint:  bt.fingerprint,
			FingerprintMatch:    fpMatch,
			BaselineOutputHash:  blOH,
			CurrentOutputHash:   bt.outputHash,
			OutputMatch:         ohMatch,
		})
	}

	// If there are extra targets on either side, matches is false
	if len(extraInBaseline) > 0 || len(extraInCurrent) > 0 {
		allMatch = false
	}

	if targets == nil {
		targets = []AuditTarget{}
	}

	result := AuditResult{
		Matches:         allMatch,
		ChainHash:       chainHash,
		ExtraInBaseline: extraInBaseline,
		ExtraInCurrent:  extraInCurrent,
		Targets:         targets,
	}

	if baseline.ChainHash != "" {
		cm := chainHash == baseline.ChainHash
		result.ChainMatch = &cm
		if !cm {
			result.Matches = false
		}
	}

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
	bc, err := newBuildContext(manifestPath, profileName, nil)
	if err != nil {
		fatalf("error: %s", err)
	}
	if err := checkBuildConstraints(bc); err != nil {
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
		if t.PreBuild != "" {
			runHook(t.PreBuild, "pre_build", name, bc.baseDir, nil)
		}
		outputPath, err := buildTargetCmd(t, bc.baseDir, scratchDir)
		if err != nil {
			fatalf("error building %s: %s", name, err)
		}
		if t.PostBuild != "" {
			absOutputPath, _ := filepath.Abs(outputPath)
			runHook(t.PostBuild, "post_build", name, bc.baseDir, []string{"OUTPUT=" + absOutputPath})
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

	// R7: Collect retained output hashes to account for hard-linked artifacts
	retainedOutputHashes := make(map[string]bool)
	for _, pdir := range prefixDirs {
		if !pdir.IsDir() { continue }
		fpDirs, err := os.ReadDir(filepath.Join(objectsDir, pdir.Name()))
		if err != nil { continue }
		for _, fpDir := range fpDirs {
			if !fpDir.IsDir() { continue }
			fp := fpDir.Name()
			if currentFPs[fp] {
				metaPath := filepath.Join(objectsDir, pdir.Name(), fp, "metadata.json")
				metaData, mErr := os.ReadFile(metaPath)
				if mErr == nil {
					var sm StoreMetadata
					if json.Unmarshal(metaData, &sm) == nil {
						retainedOutputHashes[sm.OutputHash] = true
					}
				}
			}
		}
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
				// R7: Only count freed bytes if no retained entry has the same output_hash
				metaPath := filepath.Join(entryDir, "metadata.json")
				metaData, mErr := os.ReadFile(metaPath)
				var removedOutputHash string
				if mErr == nil {
					var sm StoreMetadata
					if json.Unmarshal(metaData, &sm) == nil {
						removedOutputHash = sm.OutputHash
					}
				}
				if removedOutputHash == "" || !retainedOutputHashes[removedOutputHash] {
					size := dirSize(entryDir)
					freedBytes += size
				} else {
					// Shared artifact: only count metadata size as freed
					metaInfo, err := os.Stat(metaPath)
					if err == nil {
						freedBytes += metaInfo.Size()
					}
				}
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

// R7: dirSizeUniqueInodes counts size using unique inodes only
func dirSizeUniqueInodes(path string) int64 {
	seenInodes := make(map[uint64]bool)
	var size int64
	filepath.Walk(path, func(_ string, info os.FileInfo, err error) error {
		if err == nil && !info.IsDir() {
			if stat, ok := info.Sys().(*syscall.Stat_t); ok {
				ino := stat.Ino
				if !seenInodes[ino] {
					seenInodes[ino] = true
					size += info.Size()
				}
			} else {
				size += info.Size()
			}
		}
		return nil
	})
	return size
}

// ========== Round 2 Commands ==========

func cmdLock(args []string) {
	profileName, remaining := parseProfileFlag(args)
	targetNames, remaining := parseTargetsFlag(remaining)
	if len(remaining) < 1 {
		fatalf("usage: buildvault lock <manifest_path>")
	}
	bc, err := newBuildContext(remaining[0], profileName, targetNames)
	if err != nil {
		fatalf("error: %s", err)
	}
	if err := checkBuildConstraints(bc); err != nil {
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
			PreBuild:        t.PreBuild,
			PostBuild:       t.PostBuild,
		}
	}
	lockFile := LockFile{
		Version: 1,
		Created: time.Now().UTC().Format(time.RFC3339),
		Targets: lockTargets,
	}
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

func cmdCheck(args []string) {
	profileName, remaining := parseProfileFlag(args)
	targetNames, remaining := parseTargetsFlag(remaining)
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
	bc, err := newBuildContext(manifestPath, profileName, targetNames)
	if err != nil {
		fatalf("error: %s", err)
	}
	if err := checkBuildConstraints(bc); err != nil {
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
			PreBuild: t.PreBuild, PostBuild: t.PostBuild,
		}
	}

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
				allTransDeps := transitiveDeps(bc.manifest.Targets, name)
				for _, dep := range allTransDeps {
					if changedTargets[dep] {
						impactedBy = append(impactedBy, dep)
					}
				}
				sort.Strings(impactedBy)
			}
		} else {
			changeReasons = []string{"new_target"}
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

// ========== R5: Status Command ==========

func cmdStatus(args []string) {
	profileName, remaining := parseProfileFlag(args)
	if len(remaining) < 1 {
		fatalf("usage: buildvault status <manifest_path>")
	}
	bc, err := newBuildContext(remaining[0], profileName, nil)
	if err != nil {
		fatalf("error: %s", err)
	}
	if err := checkBuildConstraints(bc); err != nil {
		fatalf("error: %s", err)
	}

	depOutputHashes := make(map[string][]byte)
	scratchDir, _ := os.MkdirTemp("", "buildvault-status-scratch-")
	defer os.RemoveAll(scratchDir)

	type fpResult struct {
		fingerprint string
	}
	fpResults := make(map[string]fpResult)

	for _, name := range bc.order {
		t := bc.targetMap[name]
		fp, err := computeFingerprint(t, bc.baseDir, depOutputHashes)
		if err != nil {
			fatalf("error: %s", err)
		}
		meta, cacheErr := lookupStore(bc.storeRoot, fp)
		if cacheErr == nil && meta != nil {
			hashBytes, _ := hex.DecodeString(meta.OutputHash)
			depOutputHashes[name] = hashBytes
		} else {
			if t.PreBuild != "" {
				runHook(t.PreBuild, "pre_build", name, bc.baseDir, nil)
			}
			outputPath, buildErr := buildTargetCmd(t, bc.baseDir, scratchDir)
			if buildErr != nil {
				fatalf("error building %s for status: %s", name, buildErr)
			}
			if t.PostBuild != "" {
				absOutputPath, _ := filepath.Abs(outputPath)
				runHook(t.PostBuild, "post_build", name, bc.baseDir, []string{"OUTPUT=" + absOutputPath})
			}
			_, outHashRaw, hashErr := hashFile(outputPath)
			if hashErr != nil {
				fatalf("error: %s", hashErr)
			}
			depOutputHashes[name] = outHashRaw
		}
		fpResults[name] = fpResult{fingerprint: fp}
	}

	staleMap := make(map[string]int)
	objectsDir := filepath.Join(bc.storeRoot, "objects")

	currentFPs := make(map[string]bool)
	for _, name := range bc.order {
		currentFPs[fpResults[name].fingerprint] = true
	}

	prefixDirs, readErr := os.ReadDir(objectsDir)
	if readErr == nil {
		for _, pdir := range prefixDirs {
			if !pdir.IsDir() { continue }
			fpDirs, err := os.ReadDir(filepath.Join(objectsDir, pdir.Name()))
			if err != nil { continue }
			for _, fpDir := range fpDirs {
				if !fpDir.IsDir() { continue }
				fpName := fpDir.Name()
				metaPath := filepath.Join(objectsDir, pdir.Name(), fpName, "metadata.json")
				metaData, err := os.ReadFile(metaPath)
				if err != nil { continue }
				var sm StoreMetadata
				if err := json.Unmarshal(metaData, &sm); err != nil { continue }
				if !currentFPs[fpName] {
					staleMap[sm.Name]++
				}
			}
		}
	}

	// R7: Use unique inodes for store_size_bytes
	var storeSizeBytes int64
	if readErr == nil {
		storeSizeBytes = dirSizeUniqueInodes(objectsDir)
	}

	var statusTargets []StatusTarget
	totalCached := 0
	totalUncached := 0
	for _, name := range bc.order {
		fp := fpResults[name].fingerprint
		_, cacheErr := lookupStore(bc.storeRoot, fp)
		cached := cacheErr == nil
		if cached {
			totalCached++
		} else {
			totalUncached++
		}
		stale := staleMap[name]
		statusTargets = append(statusTargets, StatusTarget{
			Name: name, Fingerprint: fp, Cached: cached, StaleEntries: stale,
		})
	}

	result := StatusResult{
		Targets:        statusTargets,
		TotalCached:    totalCached,
		TotalUncached:  totalUncached,
		StoreSizeBytes: storeSizeBytes,
	}
	data, _ := json.Marshal(result)
	fmt.Println(string(data))
}

// ========== R6: Export Command ==========

func cmdExport(args []string) {
	profileName, remaining := parseProfileFlag(args)
	targetNames, remaining := parseTargetsFlag(remaining)
	outputDir, remaining := parseOutputDirFlag(remaining)

	if outputDir == "" {
		fmt.Fprintf(os.Stderr, "error: --output-dir is required for export\n")
		os.Exit(1)
	}

	if len(remaining) < 1 {
		fatalf("usage: buildvault export <manifest_path> --output-dir <dir>")
	}

	bc, err := newBuildContext(remaining[0], profileName, targetNames)
	if err != nil {
		fatalf("error: %s", err)
	}
	if err := checkBuildConstraints(bc); err != nil {
		fatalf("error: %s", err)
	}

	built, _, err := buildAllTargets(bc)
	if err != nil {
		fatalf("error: %s", err)
	}

	absOutputDir, _ := filepath.Abs(outputDir)
	os.MkdirAll(absOutputDir, 0755)

	// R7: chain hash now includes profile name
	chainHash := computeChainHash(bc.order, built, bc.profileName)

	var manifestTargets []ExportManifestTarget
	var totalBytes int64

	for _, name := range bc.order {
		bt := built[name]
		t := bc.targetMap[name]

		artifactSrc := getArtifactPath(bc.storeRoot, bt.fingerprint)
		outputFile := filepath.Base(t.Output)
		artifactDst := filepath.Join(absOutputDir, outputFile)

		if err := copyFile(artifactSrc, artifactDst); err != nil {
			fatalf("error copying artifact for %s: %s", name, err)
		}

		fi, err := os.Stat(artifactDst)
		if err != nil {
			fatalf("error stating artifact: %s", err)
		}
		totalBytes += fi.Size()

		manifestTargets = append(manifestTargets, ExportManifestTarget{
			Name:        name,
			Fingerprint: bt.fingerprint,
			OutputHash:  bt.outputHash,
			OutputFile:  outputFile,
		})
	}

	exportManifest := ExportManifest{
		Targets:   manifestTargets,
		ChainHash: chainHash,
	}
	if bc.profileName != "" {
		exportManifest.Profile = bc.profileName
	}
	manifestData, _ := json.Marshal(exportManifest)
	os.WriteFile(filepath.Join(absOutputDir, "manifest.json"), manifestData, 0644)

	exportOutput := ExportOutput{
		Exported:   len(bc.order),
		TotalBytes: totalBytes,
		OutputDir:  absOutputDir,
	}
	data, _ := json.Marshal(exportOutput)
	fmt.Println(string(data))
}

// ========== R7: Plan Command ==========

func cmdPlan(args []string) {
	profileName, remaining := parseProfileFlag(args)
	targetNames, remaining := parseTargetsFlag(remaining)
	if len(remaining) < 1 {
		fatalf("usage: buildvault plan <manifest_path>")
	}

	bc, err := newBuildContext(remaining[0], profileName, targetNames)
	if err != nil {
		fatalf("error: %s", err)
	}
	if err := checkBuildConstraints(bc); err != nil {
		fatalf("error: %s", err)
	}

	// Build a set of target names that exist in the store (any version)
	storeTargetNames := make(map[string]bool)
	objectsDir := filepath.Join(bc.storeRoot, "objects")
	prefixDirs, _ := os.ReadDir(objectsDir)
	for _, pdir := range prefixDirs {
		if !pdir.IsDir() { continue }
		fpDirs, err := os.ReadDir(filepath.Join(objectsDir, pdir.Name()))
		if err != nil { continue }
		for _, fpDir := range fpDirs {
			if !fpDir.IsDir() { continue }
			metaPath := filepath.Join(objectsDir, pdir.Name(), fpDir.Name(), "metadata.json")
			metaData, err := os.ReadFile(metaPath)
			if err != nil { continue }
			var sm StoreMetadata
			if err := json.Unmarshal(metaData, &sm); err != nil { continue }
			storeTargetNames[sm.Name] = true
		}
	}

	depOutputHashes := make(map[string][]byte)
	var planEntries []PlanEntry
	totalBuild := 0
	totalCached := 0

	for _, name := range bc.order {
		t := bc.targetMap[name]
		fp, err := computeFingerprint(t, bc.baseDir, depOutputHashes)
		if err != nil {
			fatalf("error: %s", err)
		}

		meta, cacheErr := lookupStore(bc.storeRoot, fp)
		if cacheErr == nil && meta != nil {
			// Cached
			hashBytes, _ := hex.DecodeString(meta.OutputHash)
			depOutputHashes[name] = hashBytes
			planEntries = append(planEntries, PlanEntry{
				Name:        name,
				Action:      "cached",
				Reason:      "cache hit",
				Fingerprint: fp,
				DepsReady:   true,
			})
			totalCached++
		} else {
			// Not cached - use zero hash as placeholder for downstream
			depOutputHashes[name] = make([]byte, 32)

			// Determine reason
			reason := "no cache entry"
			if storeTargetNames[name] {
				reason = "deps changed"
			}

			planEntries = append(planEntries, PlanEntry{
				Name:        name,
				Action:      "build",
				Reason:      reason,
				Fingerprint: fp,
				DepsReady:   true,
			})
			totalBuild++
		}
	}

	result := PlanResult{
		Plan:         planEntries,
		TotalBuild:   totalBuild,
		TotalCached:  totalCached,
		TotalTargets: len(planEntries),
	}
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
	case "status":
		cmdStatus(os.Args[2:])
	case "export":
		cmdExport(os.Args[2:])
	case "plan":
		cmdPlan(os.Args[2:])
	default:
		fatalf("unknown command: %s", os.Args[1])
	}
}
GOEOF

cd /app && go build -o buildvault .
