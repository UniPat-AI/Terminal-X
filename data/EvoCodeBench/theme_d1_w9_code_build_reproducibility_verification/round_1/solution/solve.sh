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
	StoreRoot string   `json:"store_root"`
	Targets   []Target `json:"targets"`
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

// ========== Helpers ==========

func fatalf(format string, args ...interface{}) {
	fmt.Fprintf(os.Stderr, format+"\n", args...)
	os.Exit(1)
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
	var m Manifest
	if err := json.Unmarshal(data, &m); err != nil {
		return nil, "", fmt.Errorf("invalid manifest: %s", err)
	}
	return &m, filepath.Dir(absPath), nil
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

// ========== Fingerprint ==========

func computeFingerprint(t *Target, baseDir string, depOutputHashes map[string][]byte) (string, error) {
	h := sha256.New()

	// 1. Source file contents sorted by path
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

	// 2. Compiler string
	h.Write([]byte(t.Compiler))

	// 3. Flags sorted, each followed by newline
	flags := make([]string, len(t.Flags))
	copy(flags, t.Flags)
	sort.Strings(flags)
	for _, f := range flags {
		h.Write([]byte(f))
		h.Write([]byte{0x0A})
	}

	// 4. Env vars sorted by key
	envKeys := make([]string, len(t.EnvCapture))
	copy(envKeys, t.EnvCapture)
	sort.Strings(envKeys)
	for _, key := range envKeys {
		val := os.Getenv(key)
		h.Write([]byte(fmt.Sprintf("%s=%s\n", key, val)))
	}

	// 5. Dep output hashes sorted by name, raw 32 bytes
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

	flags := make([]string, len(t.Flags))
	copy(flags, t.Flags)
	sort.Strings(flags)
	for _, f := range flags {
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

	// For inspect: deps use zero-filled 32-byte hashes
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
	manifest  *Manifest
	baseDir   string
	storeRoot string
	order     []string
	targetMap map[string]*Target
}

func newBuildContext(manifestPath string) (*buildContext, error) {
	m, baseDir, err := loadManifest(manifestPath)
	if err != nil {
		return nil, err
	}
	if err := validateManifest(m, baseDir); err != nil {
		return nil, err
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
		manifest:  m,
		baseDir:   baseDir,
		storeRoot: resolveStoreRoot(m.StoreRoot, baseDir),
		order:     order,
		targetMap: tmap,
	}, nil
}

// ========== Commands ==========

func cmdBuild(args []string) {
	if len(args) < 1 {
		fatalf("usage: buildvault build <manifest_path>")
	}

	bc, err := newBuildContext(args[0])
	if err != nil {
		fatalf("error: %s", err)
	}

	depOutputHashes := make(map[string][]byte)
	var results []BuildResult

	scratchDir, err := os.MkdirTemp("", "buildvault-scratch-")
	if err != nil {
		fatalf("error: %s", err)
	}
	defer os.RemoveAll(scratchDir)

	for _, name := range bc.order {
		t := bc.targetMap[name]

		fp, err := computeFingerprint(t, bc.baseDir, depOutputHashes)
		if err != nil {
			fatalf("error: %s", err)
		}

		meta, cacheErr := lookupStore(bc.storeRoot, fp)
		if cacheErr == nil && meta != nil {
			fmt.Fprintf(os.Stderr, "[cache hit] %s\n", name)
			hashBytes, _ := hex.DecodeString(meta.OutputHash)
			depOutputHashes[name] = hashBytes
			results = append(results, BuildResult{
				Name:        name,
				Fingerprint: fp,
				OutputHash:  meta.OutputHash,
				Cached:      true,
			})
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

		results = append(results, BuildResult{
			Name:        name,
			Fingerprint: fp,
			OutputHash:  outHashHex,
			Cached:      false,
		})
	}

	summary := BuildSummary{
		Targets:   results,
		StoreRoot: bc.storeRoot,
	}
	data, _ := json.Marshal(summary)
	fmt.Println(string(data))
}

func cmdVerify(args []string) {
	if len(args) < 1 {
		fatalf("usage: buildvault verify <manifest_path>")
	}

	bc, err := newBuildContext(args[0])
	if err != nil {
		fatalf("error: %s", err)
	}

	buildInDir := func(tmpBase string) (map[string]string, error) {
		tmpDir, err := os.MkdirTemp("", tmpBase)
		if err != nil {
			return nil, err
		}
		defer os.RemoveAll(tmpDir)

		// Copy all source files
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

			fp, err := computeFingerprint(t, tmpDir, depOutputHashes)
			if err != nil {
				return nil, err
			}
			_ = fp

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
		h1 := hashes1[name]
		h2 := hashes2[name]
		repro := h1 == h2
		if !repro {
			allReproducible = false
		}
		targets = append(targets, VerifyTarget{
			Name:         name,
			FirstHash:    h1,
			SecondHash:   h2,
			Reproducible: repro,
		})
	}

	result := VerifyResult{
		Reproducible: allReproducible,
		Targets:      targets,
	}
	data, _ := json.Marshal(result)
	fmt.Println(string(data))
}

func cmdInspect(args []string) {
	if len(args) < 1 {
		fatalf("usage: buildvault inspect <manifest_path>")
	}

	bc, err := newBuildContext(args[0])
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
		if deps == nil {
			deps = []string{}
		}
		sources := t.Sources
		if sources == nil {
			sources = []string{}
		}
		if td == nil {
			td = []string{}
		}

		targets = append(targets, InspectTarget{
			Name:           name,
			Sources:        sources,
			Deps:           deps,
			TransitiveDeps: td,
			Fingerprint:    fp,
		})
	}

	result := InspectResult{
		Targets:    targets,
		BuildOrder: bc.order,
	}
	data, _ := json.Marshal(result)
	fmt.Println(string(data))
}

func cmdAudit(args []string) {
	if len(args) < 3 {
		fatalf("usage: buildvault audit <manifest_path> --baseline <baseline_path>")
	}

	manifestPath := args[0]
	var baselinePath string
	for i := 1; i < len(args); i++ {
		if args[i] == "--baseline" && i+1 < len(args) {
			baselinePath = args[i+1]
			break
		}
	}
	if baselinePath == "" {
		fatalf("usage: buildvault audit <manifest_path> --baseline <baseline_path>")
	}

	bc, err := newBuildContext(manifestPath)
	if err != nil {
		fatalf("error: %s", err)
	}

	// Load baseline
	blData, err := os.ReadFile(baselinePath)
	if err != nil {
		fatalf("error: baseline not found: %s", baselinePath)
	}
	var baseline Baseline
	if err := json.Unmarshal(blData, &baseline); err != nil {
		fatalf("error: invalid baseline: %s", err)
	}

	// Build all targets
	depOutputHashes := make(map[string][]byte)
	currentFPs := make(map[string]string)
	currentOHs := make(map[string]string)

	scratchDir, _ := os.MkdirTemp("", "buildvault-audit-scratch-")
	defer os.RemoveAll(scratchDir)

	for _, name := range bc.order {
		t := bc.targetMap[name]

		fp, err := computeFingerprint(t, bc.baseDir, depOutputHashes)
		if err != nil {
			fatalf("error: %s", err)
		}
		currentFPs[name] = fp

		meta, cacheErr := lookupStore(bc.storeRoot, fp)
		if cacheErr == nil && meta != nil {
			hashBytes, _ := hex.DecodeString(meta.OutputHash)
			depOutputHashes[name] = hashBytes
			currentOHs[name] = meta.OutputHash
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
		currentOHs[name] = outHashHex

		storeMeta := StoreMetadata{
			Name:           name,
			Fingerprint:    fp,
			OutputHash:     outHashHex,
			Compiler:       t.Compiler,
			Flags:          t.Flags,
			Sources:        t.Sources,
			BuildTimestamp:  time.Now().UTC().Format(time.RFC3339),
		}
		storeArtifact(bc.storeRoot, fp, outputPath, storeMeta)
	}

	allMatch := true
	var targets []AuditTarget
	for _, name := range bc.order {
		bl, ok := baseline.Targets[name]
		blFP := ""
		blOH := ""
		fpMatch := false
		ohMatch := false
		if ok {
			blFP = bl.Fingerprint
			blOH = bl.OutputHash
			fpMatch = blFP == currentFPs[name]
			ohMatch = blOH == currentOHs[name]
		}
		if !fpMatch || !ohMatch {
			allMatch = false
		}
		targets = append(targets, AuditTarget{
			Name:                name,
			BaselineFingerprint: blFP,
			CurrentFingerprint:  currentFPs[name],
			FingerprintMatch:    fpMatch,
			BaselineOutputHash:  blOH,
			CurrentOutputHash:   currentOHs[name],
			OutputMatch:         ohMatch,
		})
	}

	result := AuditResult{
		Matches: allMatch,
		Targets: targets,
	}
	data, _ := json.Marshal(result)
	fmt.Println(string(data))
}

func cmdGC(args []string) {
	var manifestPath, storeRootArg string
	for i := 0; i < len(args); i++ {
		if args[i] == "--manifest" && i+1 < len(args) {
			manifestPath = args[i+1]
			i++
		} else if storeRootArg == "" {
			storeRootArg = args[i]
		}
	}

	if manifestPath == "" || storeRootArg == "" {
		fatalf("usage: buildvault gc --manifest <manifest_path> <store_root>")
	}

	bc, err := newBuildContext(manifestPath)
	if err != nil {
		fatalf("error: %s", err)
	}

	// Compute current fingerprints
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
			Name:           name,
			Fingerprint:    fp,
			OutputHash:     outHashHex,
			Compiler:       t.Compiler,
			Flags:          t.Flags,
			Sources:        t.Sources,
			BuildTimestamp:  time.Now().UTC().Format(time.RFC3339),
		}
		storeArtifact(absStoreRoot, fp, outputPath, storeMeta)
	}

	// Scan store and remove non-referenced entries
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
		if err == nil && !info.IsDir() {
			size += info.Size()
		}
		return nil
	})
	return size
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
	default:
		fatalf("unknown command: %s", os.Args[1])
	}
}
GOEOF

cd /app && go build -o buildvault .
