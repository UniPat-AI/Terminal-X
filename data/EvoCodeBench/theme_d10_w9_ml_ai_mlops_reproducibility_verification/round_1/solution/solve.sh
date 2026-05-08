#!/bin/bash
set -e

cd /app

cat > main.go << 'GOEOF'
package main

import (
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintf(os.Stderr, "Usage: repro-verify <subcommand> [args...]\n")
		os.Exit(1)
	}
	switch os.Args[1] {
	case "verify-checkpoint":
		if len(os.Args) < 3 {
			fmt.Fprintf(os.Stderr, "Usage: repro-verify verify-checkpoint <file>\n")
			os.Exit(1)
		}
		verifyCheckpoint(os.Args[2])
	case "compare-outputs":
		compareOutputs(os.Args[2:])
	case "validate-manifest":
		if len(os.Args) < 3 {
			fmt.Fprintf(os.Stderr, "Usage: repro-verify validate-manifest <file>\n")
			os.Exit(1)
		}
		validateManifest(os.Args[2])
	case "audit-lineage":
		if len(os.Args) < 3 {
			fmt.Fprintf(os.Stderr, "Usage: repro-verify audit-lineage <file>\n")
			os.Exit(1)
		}
		auditLineage(os.Args[2])
	case "generate-report":
		generateReport(os.Args[2:])
	case "merge-checkpoints":
		mergeCheckpoints(os.Args[2:])
	case "drift-analysis":
		driftAnalysis(os.Args[2:])
	default:
		fmt.Fprintf(os.Stderr, "Unknown subcommand: %s\n", os.Args[1])
		os.Exit(1)
	}
}

type TensorInfo struct {
	Name     string  `json:"name"`
	Dtype    string  `json:"dtype"`
	Shape    []int   `json:"shape"`
	Checksum string  `json:"checksum"`
	Data     []byte  `json:"-"`
}

type CheckpointResult struct {
	Valid        bool                   `json:"valid"`
	Error        string                 `json:"error,omitempty"`
	FormatVer    int                    `json:"format_version,omitempty"`
	NumTensors   int                    `json:"num_tensors,omitempty"`
	Metadata     map[string]interface{} `json:"metadata,omitempty"`
	Tensors      []TensorOutputInfo     `json:"tensors,omitempty"`
	FileChecksum string                 `json:"file_checksum,omitempty"`
}

type TensorOutputInfo struct {
	Name     string `json:"name"`
	Dtype    string `json:"dtype"`
	Shape    []int  `json:"shape"`
	Checksum string `json:"checksum"`
}

func dtypeSize(dtype uint8) int {
	switch dtype {
	case 0: return 4
	case 1: return 8
	case 2: return 4
	case 3: return 8
	}
	return 0
}

func dtypeName(dtype uint8) string {
	switch dtype {
	case 0: return "float32"
	case 1: return "float64"
	case 2: return "int32"
	case 3: return "int64"
	}
	return "unknown"
}

func parseCheckpoint(filename string) (*CheckpointResult, []TensorInfo) {
	data, err := os.ReadFile(filename)
	if err != nil {
		return &CheckpointResult{Valid: false, Error: fmt.Sprintf("cannot read file: %v", err)}, nil
	}
	if len(data) < 16 {
		return &CheckpointResult{Valid: false, Error: "file too short for header"}, nil
	}
	magic := string(data[0:4])
	if magic != "MLCK" {
		return &CheckpointResult{Valid: false, Error: "invalid magic bytes"}, nil
	}
	version := binary.LittleEndian.Uint32(data[4:8])
	if version != 1 {
		return &CheckpointResult{Valid: false, Error: fmt.Sprintf("unsupported version: %d", version)}, nil
	}
	numTensors := binary.LittleEndian.Uint32(data[8:12])
	metaLen := binary.LittleEndian.Uint32(data[12:16])
	offset := 16
	if offset+int(metaLen) > len(data) {
		return &CheckpointResult{Valid: false, Error: "file truncated in metadata section"}, nil
	}
	metaJSON := data[offset : offset+int(metaLen)]
	var metadata map[string]interface{}
	if err := json.Unmarshal(metaJSON, &metadata); err != nil {
		return &CheckpointResult{Valid: false, Error: fmt.Sprintf("invalid metadata JSON: %v", err)}, nil
	}
	offset += int(metaLen)
	tensors := make([]TensorInfo, 0, numTensors)
	tensorOutputs := make([]TensorOutputInfo, 0, numTensors)
	for i := 0; i < int(numTensors); i++ {
		if offset+4 > len(data) {
			return &CheckpointResult{Valid: false, Error: fmt.Sprintf("file truncated at tensor %d name length", i)}, nil
		}
		nameLen := binary.LittleEndian.Uint32(data[offset : offset+4])
		offset += 4
		if offset+int(nameLen) > len(data) {
			return &CheckpointResult{Valid: false, Error: fmt.Sprintf("file truncated at tensor %d name", i)}, nil
		}
		name := string(data[offset : offset+int(nameLen)])
		offset += int(nameLen)
		if offset+1 > len(data) {
			return &CheckpointResult{Valid: false, Error: fmt.Sprintf("file truncated at tensor %d dtype", i)}, nil
		}
		dtype := data[offset]
		offset += 1
		if dtype > 3 {
			return &CheckpointResult{Valid: false, Error: fmt.Sprintf("invalid dtype %d for tensor %s", dtype, name)}, nil
		}
		if offset+4 > len(data) {
			return &CheckpointResult{Valid: false, Error: fmt.Sprintf("file truncated at tensor %d ndim", i)}, nil
		}
		ndim := binary.LittleEndian.Uint32(data[offset : offset+4])
		offset += 4
		shape := make([]int, ndim)
		totalElements := 1
		for d := 0; d < int(ndim); d++ {
			if offset+4 > len(data) {
				return &CheckpointResult{Valid: false, Error: fmt.Sprintf("file truncated at tensor %d shape[%d]", i, d)}, nil
			}
			dim := binary.LittleEndian.Uint32(data[offset : offset+4])
			shape[d] = int(dim)
			totalElements *= int(dim)
			offset += 4
		}
		dataSize := totalElements * dtypeSize(dtype)
		if offset+dataSize > len(data) {
			return &CheckpointResult{Valid: false, Error: fmt.Sprintf("file truncated at tensor %d data", i)}, nil
		}
		tensorData := data[offset : offset+dataSize]
		offset += dataSize
		h := sha256.Sum256(tensorData)
		checksum := hex.EncodeToString(h[:])
		tensors = append(tensors, TensorInfo{Name: name, Dtype: dtypeName(dtype), Shape: shape, Checksum: checksum, Data: tensorData})
		tensorOutputs = append(tensorOutputs, TensorOutputInfo{Name: name, Dtype: dtypeName(dtype), Shape: shape, Checksum: checksum})
	}
	if offset+32 > len(data) {
		return &CheckpointResult{Valid: false, Error: "file truncated at checksum footer"}, nil
	}
	storedChecksum := data[offset : offset+32]
	computedChecksum := sha256.Sum256(data[:offset])
	if !bytesEqual(storedChecksum, computedChecksum[:]) {
		return &CheckpointResult{Valid: false, Error: "file checksum mismatch"}, nil
	}
	fileChecksumHex := hex.EncodeToString(computedChecksum[:])
	result := &CheckpointResult{
		Valid:        true,
		FormatVer:    1,
		NumTensors:   int(numTensors),
		Metadata:     metadata,
		Tensors:      tensorOutputs,
		FileChecksum: fileChecksumHex,
	}
	return result, tensors
}

func bytesEqual(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func verifyCheckpoint(filename string) {
	result, _ := parseCheckpoint(filename)
	out, _ := json.MarshalIndent(result, "", "  ")
	fmt.Println(string(out))
	if !result.Valid {
		os.Exit(1)
	}
}

type CompareResult struct {
	Match         bool               `json:"match"`
	Mode          string             `json:"mode"`
	Atol          float64            `json:"atol"`
	Rtol          float64            `json:"rtol"`
	TensorResults []TensorCompResult `json:"tensor_results"`
	MissingIn1    []string           `json:"missing_in_file1"`
	MissingIn2    []string           `json:"missing_in_file2"`
}

type TensorCompResult struct {
	Name          string  `json:"name"`
	Match         bool    `json:"match"`
	MaxAbsDiff    float64 `json:"max_abs_diff"`
	MaxRelDiff    float64 `json:"max_rel_diff"`
	NumMismatches int     `json:"num_mismatches"`
	TotalElements int     `json:"total_elements"`
}

func compareOutputs(args []string) {
	if len(args) < 2 {
		fmt.Fprintf(os.Stderr, "Usage: repro-verify compare-outputs <file1> <file2> [--atol F] [--rtol F] [--mode strict|relaxed]\n")
		os.Exit(1)
	}
	file1 := args[0]
	file2 := args[1]
	atol := 1e-7
	rtol := 1e-5
	mode := "strict"
	for i := 2; i < len(args); i++ {
		switch args[i] {
		case "--atol":
			i++
			if v, err := strconv.ParseFloat(args[i], 64); err == nil {
				atol = v
			}
		case "--rtol":
			i++
			if v, err := strconv.ParseFloat(args[i], 64); err == nil {
				rtol = v
			}
		case "--mode":
			i++
			mode = args[i]
		}
	}
	res1, tensors1 := parseCheckpoint(file1)
	if !res1.Valid {
		fmt.Fprintf(os.Stderr, "File 1 invalid: %s\n", res1.Error)
		os.Exit(1)
	}
	res2, tensors2 := parseCheckpoint(file2)
	if !res2.Valid {
		fmt.Fprintf(os.Stderr, "File 2 invalid: %s\n", res2.Error)
		os.Exit(1)
	}
	tensorMap1 := make(map[string]TensorInfo)
	tensorMap2 := make(map[string]TensorInfo)
	for _, t := range tensors1 {
		tensorMap1[t.Name] = t
	}
	for _, t := range tensors2 {
		tensorMap2[t.Name] = t
	}
	var results []TensorCompResult
	var missingIn1, missingIn2 []string
	allMatch := true
	for _, t := range tensors1 {
		if _, ok := tensorMap2[t.Name]; !ok {
			missingIn2 = append(missingIn2, t.Name)
			allMatch = false
		}
	}
	for _, t := range tensors2 {
		if _, ok := tensorMap1[t.Name]; !ok {
			missingIn1 = append(missingIn1, t.Name)
			allMatch = false
		}
	}
	for _, t1 := range tensors1 {
		t2, ok := tensorMap2[t1.Name]
		if !ok {
			continue
		}
		comp := compareTensorData(t1, t2, atol, rtol, mode)
		results = append(results, comp)
		if !comp.Match {
			allMatch = false
		}
	}
	if missingIn1 == nil {
		missingIn1 = []string{}
	}
	if missingIn2 == nil {
		missingIn2 = []string{}
	}
	compResult := CompareResult{
		Match:         allMatch,
		Mode:          mode,
		Atol:          atol,
		Rtol:          rtol,
		TensorResults: results,
		MissingIn1:    missingIn1,
		MissingIn2:    missingIn2,
	}
	out, _ := json.MarshalIndent(compResult, "", "  ")
	fmt.Println(string(out))
	if !allMatch {
		os.Exit(1)
	}
}

func compareTensorData(t1, t2 TensorInfo, atol, rtol float64, mode string) TensorCompResult {
	totalElements := 1
	for _, d := range t1.Shape {
		totalElements *= d
	}
	numMismatches := 0
	maxAbsDiff := 0.0
	maxRelDiff := 0.0
	for i := 0; i < totalElements; i++ {
		v1 := readElement(t1.Data, t1.Dtype, i)
		v2 := readElement(t2.Data, t2.Dtype, i)
		absDiff := math.Abs(v1 - v2)
		threshold := atol + rtol*math.Abs(v2)
		if absDiff > threshold {
			numMismatches++
		}
		if absDiff > maxAbsDiff {
			maxAbsDiff = absDiff
		}
		relDiff := 0.0
		if math.Abs(v2) > 1e-30 {
			relDiff = absDiff / math.Abs(v2)
		}
		if relDiff > maxRelDiff {
			maxRelDiff = relDiff
		}
	}
	match := false
	if mode == "strict" {
		match = numMismatches == 0
	} else {
		outlierRatio := float64(numMismatches) / float64(totalElements)
		match = outlierRatio <= 0.001
	}
	return TensorCompResult{
		Name:          t1.Name,
		Match:         match,
		MaxAbsDiff:    maxAbsDiff,
		MaxRelDiff:    maxRelDiff,
		NumMismatches: numMismatches,
		TotalElements: totalElements,
	}
}

func readElement(data []byte, dtype string, index int) float64 {
	switch dtype {
	case "float32":
		offset := index * 4
		bits := binary.LittleEndian.Uint32(data[offset : offset+4])
		return float64(math.Float32frombits(bits))
	case "float64":
		offset := index * 8
		bits := binary.LittleEndian.Uint64(data[offset : offset+8])
		return math.Float64frombits(bits)
	case "int32":
		offset := index * 4
		val := int32(binary.LittleEndian.Uint32(data[offset : offset+4]))
		return float64(val)
	case "int64":
		offset := index * 8
		val := int64(binary.LittleEndian.Uint64(data[offset : offset+8]))
		return float64(val)
	}
	return 0
}

func validateManifest(filename string) {
	data, err := os.ReadFile(filename)
	if err != nil {
		result := map[string]interface{}{"valid": false, "errors": []string{fmt.Sprintf("cannot read file: %v", err)}}
		out, _ := json.MarshalIndent(result, "", "  ")
		fmt.Println(string(out))
		os.Exit(1)
		return
	}
	parsed := parseTOML(string(data))
	var errors []string
	var warnings []string
	if getNestedString(parsed, "experiment", "name") == "" {
		errors = append(errors, "missing required field: experiment.name")
	}
	ts := getNestedString(parsed, "experiment", "timestamp")
	if ts == "" {
		errors = append(errors, "missing required field: experiment.timestamp")
	} else {
		if _, err := time.Parse(time.RFC3339, ts); err != nil {
			errors = append(errors, "invalid timestamp format")
		}
	}
	pyVer := getNestedString(parsed, "environment", "python_version")
	if pyVer == "" {
		errors = append(errors, "missing required field: environment.python_version")
	}
	seedStr := getNestedString(parsed, "environment", "seed")
	if seedStr == "" {
		errors = append(errors, "missing required field: environment.seed")
	} else {
		if v, err := strconv.Atoi(seedStr); err != nil || v < 0 {
			errors = append(errors, "environment.seed must be a non-negative integer")
		}
	}
	detStr := getNestedString(parsed, "environment", "deterministic")
	if detStr == "" {
		errors = append(errors, "missing required field: environment.deterministic")
	}
	if !hasDependencies(parsed) {
		errors = append(errors, "missing required field: dependencies")
	}
	if getNestedString(parsed, "outputs", "checkpoint_path") == "" {
		errors = append(errors, "missing required field: outputs.checkpoint_path")
	}
	if !hasMetrics(parsed) {
		errors = append(errors, "missing required field: outputs.metrics")
	}
	if getNestedString(parsed, "environment", "gpu_id") == "" {
		warnings = append(warnings, "optional field 'environment.gpu_id' missing")
	}
	if getNestedString(parsed, "environment", "cuda_version") == "" {
		warnings = append(warnings, "optional field 'environment.cuda_version' missing")
	}
	if getNestedString(parsed, "git", "commit") == "" {
		warnings = append(warnings, "optional field 'git.commit' missing")
	}
	if getNestedString(parsed, "git", "branch") == "" {
		warnings = append(warnings, "optional field 'git.branch' missing")
	}
	if len(errors) > 0 {
		result := map[string]interface{}{"valid": false, "errors": errors}
		out, _ := json.MarshalIndent(result, "", "  ")
		fmt.Println(string(out))
		os.Exit(1)
	} else {
		result := map[string]interface{}{"valid": true, "warnings": warnings}
		out, _ := json.MarshalIndent(result, "", "  ")
		fmt.Println(string(out))
	}
}

func parseTOML(content string) map[string]map[string]string {
	result := make(map[string]map[string]string)
	currentSection := ""
	depCount := 0
	hasDeps := false
	hasMetricsField := false
	for _, line := range strings.Split(content, "\n") {
		line = strings.TrimSpace(line)
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		if strings.HasPrefix(line, "[[dependencies]]") {
			hasDeps = true
			currentSection = fmt.Sprintf("dep_%d", depCount)
			depCount++
			continue
		}
		if strings.HasPrefix(line, "[") && strings.HasSuffix(line, "]") {
			currentSection = line[1 : len(line)-1]
			if _, ok := result[currentSection]; !ok {
				result[currentSection] = make(map[string]string)
			}
			continue
		}
		parts := strings.SplitN(line, "=", 2)
		if len(parts) == 2 {
			key := strings.TrimSpace(parts[0])
			val := strings.TrimSpace(parts[1])
			val = strings.Trim(val, "\"")
			if currentSection == "" {
				if _, ok := result["_root"]; !ok {
					result["_root"] = make(map[string]string)
				}
				result["_root"][key] = val
			} else {
				if _, ok := result[currentSection]; !ok {
					result[currentSection] = make(map[string]string)
				}
				result[currentSection][key] = val
			}
			if currentSection == "outputs.metrics" {
				hasMetricsField = true
			}
		}
	}
	if hasDeps {
		if _, ok := result["_meta"]; !ok {
			result["_meta"] = make(map[string]string)
		}
		result["_meta"]["has_dependencies"] = "true"
	}
	if hasMetricsField {
		if _, ok := result["_meta"]; !ok {
			result["_meta"] = make(map[string]string)
		}
		result["_meta"]["has_metrics"] = "true"
	}
	return result
}

func getNestedString(parsed map[string]map[string]string, section, key string) string {
	if s, ok := parsed[section]; ok {
		if v, ok := s[key]; ok {
			return v
		}
	}
	return ""
}

func hasDependencies(parsed map[string]map[string]string) bool {
	if m, ok := parsed["_meta"]; ok {
		return m["has_dependencies"] == "true"
	}
	return false
}

func hasMetrics(parsed map[string]map[string]string) bool {
	if m, ok := parsed["_meta"]; ok {
		return m["has_metrics"] == "true"
	}
	return false
}

type LineageExperiment struct {
	ID             string   `json:"id"`
	Name           string   `json:"name"`
	Parents        []string `json:"parents"`
	CheckpointHash string   `json:"checkpoint_hash"`
	Timestamp      string   `json:"timestamp"`
}

type LineageInput struct {
	Experiments []LineageExperiment `json:"experiments"`
}

type LineageResult struct {
	Valid     bool     `json:"valid"`
	Errors   []string `json:"errors,omitempty"`
	NumExps  int      `json:"num_experiments,omitempty"`
	NumRoots int      `json:"num_roots,omitempty"`
	NumLeaves int     `json:"num_leaves,omitempty"`
	MaxDepth int      `json:"max_depth,omitempty"`
	TopoOrder []string `json:"topological_order,omitempty"`
}

func auditLineage(filename string) {
	data, err := os.ReadFile(filename)
	if err != nil {
		result := LineageResult{Valid: false, Errors: []string{fmt.Sprintf("cannot read file: %v", err)}}
		out, _ := json.MarshalIndent(result, "", "  ")
		fmt.Println(string(out))
		os.Exit(1)
		return
	}
	var input LineageInput
	if err := json.Unmarshal(data, &input); err != nil {
		result := LineageResult{Valid: false, Errors: []string{fmt.Sprintf("invalid JSON: %v", err)}}
		out, _ := json.MarshalIndent(result, "", "  ")
		fmt.Println(string(out))
		os.Exit(1)
		return
	}
	var errors []string
	idSet := make(map[string]bool)
	idToExp := make(map[string]LineageExperiment)
	for _, exp := range input.Experiments {
		if idSet[exp.ID] {
			errors = append(errors, fmt.Sprintf("duplicate id: %s", exp.ID))
		}
		idSet[exp.ID] = true
		idToExp[exp.ID] = exp
		if exp.CheckpointHash == "" {
			errors = append(errors, fmt.Sprintf("empty checkpoint_hash for: %s", exp.ID))
		}
	}
	for _, exp := range input.Experiments {
		for _, parent := range exp.Parents {
			if !idSet[parent] {
				errors = append(errors, fmt.Sprintf("unresolved parent reference: %s in experiment %s", parent, exp.ID))
			}
		}
	}
	children := make(map[string][]string)
	inDegree := make(map[string]int)
	for _, exp := range input.Experiments {
		if _, ok := inDegree[exp.ID]; !ok {
			inDegree[exp.ID] = 0
		}
		for _, parent := range exp.Parents {
			children[parent] = append(children[parent], exp.ID)
			inDegree[exp.ID]++
		}
	}
	var queue []string
	for _, exp := range input.Experiments {
		if inDegree[exp.ID] == 0 {
			queue = append(queue, exp.ID)
		}
	}
	var topoOrder []string
	for len(queue) > 0 {
		node := queue[0]
		queue = queue[1:]
		topoOrder = append(topoOrder, node)
		for _, child := range children[node] {
			inDegree[child]--
			if inDegree[child] == 0 {
				queue = append(queue, child)
			}
		}
	}
	if len(topoOrder) != len(input.Experiments) {
		cycleNodes := []string{}
		for _, exp := range input.Experiments {
			if inDegree[exp.ID] > 0 {
				cycleNodes = append(cycleNodes, exp.ID)
			}
		}
		errors = append(errors, fmt.Sprintf("cycle detected involving: %s", strings.Join(cycleNodes, ", ")))
	}
	for _, exp := range input.Experiments {
		childTime, err1 := time.Parse(time.RFC3339, exp.Timestamp)
		if err1 != nil {
			continue
		}
		for _, parent := range exp.Parents {
			if parentExp, ok := idToExp[parent]; ok {
				parentTime, err2 := time.Parse(time.RFC3339, parentExp.Timestamp)
				if err2 != nil {
					continue
				}
				if !childTime.After(parentTime) {
					errors = append(errors, fmt.Sprintf("timestamp violation: %s (%s) has parent %s (%s)",
						exp.ID, exp.Timestamp, parent, parentExp.Timestamp))
				}
			}
		}
	}
	if len(errors) > 0 {
		result := LineageResult{Valid: false, Errors: errors}
		out, _ := json.MarshalIndent(result, "", "  ")
		fmt.Println(string(out))
		os.Exit(1)
		return
	}
	numRoots := 0
	numLeaves := 0
	for _, exp := range input.Experiments {
		if len(exp.Parents) == 0 {
			numRoots++
		}
		if len(children[exp.ID]) == 0 {
			numLeaves++
		}
	}
	depths := make(map[string]int)
	var computeDepth func(id string) int
	computeDepth = func(id string) int {
		if d, ok := depths[id]; ok {
			return d
		}
		exp := idToExp[id]
		maxParentDepth := 0
		for _, parent := range exp.Parents {
			pd := computeDepth(parent)
			if pd > maxParentDepth {
				maxParentDepth = pd
			}
		}
		depths[id] = maxParentDepth + 1
		return depths[id]
	}
	maxDepth := 0
	for _, exp := range input.Experiments {
		d := computeDepth(exp.ID)
		if d > maxDepth {
			maxDepth = d
		}
	}
	result := LineageResult{
		Valid:     true,
		NumExps:   len(input.Experiments),
		NumRoots:  numRoots,
		NumLeaves: numLeaves,
		MaxDepth:  maxDepth,
		TopoOrder: topoOrder,
	}
	out, _ := json.MarshalIndent(result, "", "  ")
	fmt.Println(string(out))
}

func generateReport(args []string) {
	if len(args) < 1 {
		fmt.Fprintf(os.Stderr, "Usage: repro-verify generate-report <manifest.toml> [flags]\n")
		os.Exit(1)
	}
	manifestFile := args[0]
	var checkpointFile, compareFile, lineageFile string
	for i := 1; i < len(args); i++ {
		switch args[i] {
		case "--checkpoint":
			i++
			checkpointFile = args[i]
		case "--compare":
			i++
			compareFile = args[i]
		case "--lineage":
			i++
			lineageFile = args[i]
		}
	}
	report := make(map[string]interface{})
	report["report_version"] = "1.0"
	report["timestamp"] = time.Now().UTC().Format(time.RFC3339)
	overallReproducible := true
	var issues []string
	// Validate manifest
	manifestData, err := os.ReadFile(manifestFile)
	if err != nil {
		report["manifest"] = map[string]interface{}{"valid": false, "errors": []string{err.Error()}}
		overallReproducible = false
		issues = append(issues, "Manifest file cannot be read")
	} else {
		parsed := parseTOML(string(manifestData))
		var mErrors []string
		var mWarnings []string
		if getNestedString(parsed, "experiment", "name") == "" {
			mErrors = append(mErrors, "missing required field: experiment.name")
		}
		ts := getNestedString(parsed, "experiment", "timestamp")
		if ts == "" {
			mErrors = append(mErrors, "missing required field: experiment.timestamp")
		} else if _, e := time.Parse(time.RFC3339, ts); e != nil {
			mErrors = append(mErrors, "invalid timestamp format")
		}
		if getNestedString(parsed, "environment", "python_version") == "" {
			mErrors = append(mErrors, "missing required field: environment.python_version")
		}
		seedStr := getNestedString(parsed, "environment", "seed")
		if seedStr == "" {
			mErrors = append(mErrors, "missing required field: environment.seed")
		}
		if getNestedString(parsed, "environment", "deterministic") == "" {
			mErrors = append(mErrors, "missing required field: environment.deterministic")
		}
		if !hasDependencies(parsed) {
			mErrors = append(mErrors, "missing required field: dependencies")
		}
		if getNestedString(parsed, "outputs", "checkpoint_path") == "" {
			mErrors = append(mErrors, "missing required field: outputs.checkpoint_path")
		}
		if !hasMetrics(parsed) {
			mErrors = append(mErrors, "missing required field: outputs.metrics")
		}
		if getNestedString(parsed, "environment", "gpu_id") == "" {
			mWarnings = append(mWarnings, "optional field 'environment.gpu_id' missing")
		}
		if getNestedString(parsed, "environment", "cuda_version") == "" {
			mWarnings = append(mWarnings, "optional field 'environment.cuda_version' missing")
		}
		if getNestedString(parsed, "git", "commit") == "" {
			mWarnings = append(mWarnings, "optional field 'git.commit' missing")
		}
		if getNestedString(parsed, "git", "branch") == "" {
			mWarnings = append(mWarnings, "optional field 'git.branch' missing")
		}
		if len(mErrors) > 0 {
			report["manifest"] = map[string]interface{}{"valid": false, "errors": mErrors}
			overallReproducible = false
			issues = append(issues, "Manifest validation failed")
		} else {
			report["manifest"] = map[string]interface{}{"valid": true, "warnings": mWarnings}
		}
	}
	// Verify checkpoint
	if checkpointFile != "" {
		ckResult, _ := parseCheckpoint(checkpointFile)
		if ckResult.Valid {
			report["checkpoint"] = map[string]interface{}{
				"valid": true, "num_tensors": ckResult.NumTensors, "file_checksum": ckResult.FileChecksum,
			}
		} else {
			report["checkpoint"] = map[string]interface{}{"valid": false, "error": ckResult.Error}
			overallReproducible = false
			issues = append(issues, fmt.Sprintf("Checkpoint verification failed: %s", ckResult.Error))
		}
	}
	// Compare outputs
	if compareFile != "" && checkpointFile != "" {
		_, tensors1 := parseCheckpoint(checkpointFile)
		res2, tensors2 := parseCheckpoint(compareFile)
		if res2 != nil && res2.Valid && tensors1 != nil && tensors2 != nil {
			tensorMap1 := make(map[string]TensorInfo)
			tensorMap2 := make(map[string]TensorInfo)
			for _, t := range tensors1 {
				tensorMap1[t.Name] = t
			}
			for _, t := range tensors2 {
				tensorMap2[t.Name] = t
			}
			totalTensors := 0
			diffTensors := 0
			for _, t1 := range tensors1 {
				if t2, ok := tensorMap2[t1.Name]; ok {
					totalTensors++
					comp := compareTensorData(t1, t2, 1e-7, 1e-5, "strict")
					if !comp.Match {
						diffTensors++
					}
				}
			}
			compMatch := diffTensors == 0
			report["comparison"] = map[string]interface{}{
				"match":   compMatch,
				"summary": fmt.Sprintf("%d/%d tensors differ", diffTensors, totalTensors),
			}
			if !compMatch {
				overallReproducible = false
				issues = append(issues, fmt.Sprintf("Tensor comparison failed: %d tensors differ beyond tolerance", diffTensors))
			}
		} else {
			report["comparison"] = map[string]interface{}{"match": false, "summary": "comparison file invalid"}
			overallReproducible = false
			issues = append(issues, "Comparison file is invalid")
		}
	}
	// Audit lineage
	if lineageFile != "" {
		lineageData, err := os.ReadFile(lineageFile)
		if err != nil {
			report["lineage"] = map[string]interface{}{"valid": false, "errors": []string{err.Error()}}
			overallReproducible = false
			issues = append(issues, "Lineage file cannot be read")
		} else {
			var input LineageInput
			if err := json.Unmarshal(lineageData, &input); err != nil {
				report["lineage"] = map[string]interface{}{"valid": false, "errors": []string{err.Error()}}
				overallReproducible = false
				issues = append(issues, "Lineage file has invalid JSON")
			} else {
				lineageValid, lineageDepth := quickLineageCheck(input)
				if lineageValid {
					report["lineage"] = map[string]interface{}{"valid": true, "depth": lineageDepth}
				} else {
					report["lineage"] = map[string]interface{}{"valid": false}
					overallReproducible = false
					issues = append(issues, "Lineage validation failed")
				}
			}
		}
	}
	if issues == nil {
		issues = []string{}
	}
	report["overall_reproducible"] = overallReproducible
	report["issues"] = issues
	out, _ := json.MarshalIndent(report, "", "  ")
	fmt.Println(string(out))
	if !overallReproducible {
		os.Exit(1)
	}
}

func quickLineageCheck(input LineageInput) (bool, int) {
	idSet := make(map[string]bool)
	idToExp := make(map[string]LineageExperiment)
	for _, exp := range input.Experiments {
		if idSet[exp.ID] {
			return false, 0
		}
		idSet[exp.ID] = true
		idToExp[exp.ID] = exp
		if exp.CheckpointHash == "" {
			return false, 0
		}
	}
	for _, exp := range input.Experiments {
		for _, parent := range exp.Parents {
			if !idSet[parent] {
				return false, 0
			}
		}
	}
	children := make(map[string][]string)
	inDegree := make(map[string]int)
	for _, exp := range input.Experiments {
		if _, ok := inDegree[exp.ID]; !ok {
			inDegree[exp.ID] = 0
		}
		for _, parent := range exp.Parents {
			children[parent] = append(children[parent], exp.ID)
			inDegree[exp.ID]++
		}
	}
	var queue []string
	for _, exp := range input.Experiments {
		if inDegree[exp.ID] == 0 {
			queue = append(queue, exp.ID)
		}
	}
	count := 0
	for len(queue) > 0 {
		node := queue[0]
		queue = queue[1:]
		count++
		for _, child := range children[node] {
			inDegree[child]--
			if inDegree[child] == 0 {
				queue = append(queue, child)
			}
		}
	}
	if count != len(input.Experiments) {
		return false, 0
	}
	for _, exp := range input.Experiments {
		childTime, err1 := time.Parse(time.RFC3339, exp.Timestamp)
		if err1 != nil {
			continue
		}
		for _, parent := range exp.Parents {
			if parentExp, ok := idToExp[parent]; ok {
				parentTime, err2 := time.Parse(time.RFC3339, parentExp.Timestamp)
				if err2 != nil {
					continue
				}
				if !childTime.After(parentTime) {
					return false, 0
				}
			}
		}
	}
	depths := make(map[string]int)
	var computeDepth func(id string) int
	computeDepth = func(id string) int {
		if d, ok := depths[id]; ok {
			return d
		}
		exp := idToExp[id]
		maxParentDepth := 0
		for _, parent := range exp.Parents {
			pd := computeDepth(parent)
			if pd > maxParentDepth {
				maxParentDepth = pd
			}
		}
		depths[id] = maxParentDepth + 1
		return depths[id]
	}
	maxDepth := 0
	for _, exp := range input.Experiments {
		d := computeDepth(exp.ID)
		if d > maxDepth {
			maxDepth = d
		}
	}
	return true, maxDepth
}

// Unused io import suppressor
var _ = io.Discard

func dtypeCode(name string) uint8 {
	switch name {
	case "float32": return 0
	case "float64": return 1
	case "int32": return 2
	case "int64": return 3
	}
	return 0
}

func promoteDtype(a, b string) string {
	if a == b { return a }
	pair := a + "+" + b
	switch pair {
	case "float32+float64", "float64+float32": return "float64"
	case "int32+float32", "float32+int32": return "float32"
	case "int64+float64", "float64+int64": return "float64"
	case "int32+int64", "int64+int32": return "int64"
	}
	return "float64"
}

func convertToFloat64Slice(data []byte, dtype string, count int) []float64 {
	result := make([]float64, count)
	for i := 0; i < count; i++ {
		result[i] = readElement(data, dtype, i)
	}
	return result
}

func float64ToBytes(vals []float64, dtype string) []byte {
	var buf []byte
	for _, v := range vals {
		switch dtype {
		case "float32":
			b := make([]byte, 4)
			binary.LittleEndian.PutUint32(b, math.Float32bits(float32(v)))
			buf = append(buf, b...)
		case "float64":
			b := make([]byte, 8)
			binary.LittleEndian.PutUint64(b, math.Float64bits(v))
			buf = append(buf, b...)
		case "int32":
			b := make([]byte, 4)
			binary.LittleEndian.PutUint32(b, uint32(int32(v)))
			buf = append(buf, b...)
		case "int64":
			b := make([]byte, 8)
			binary.LittleEndian.PutUint64(b, uint64(int64(v)))
			buf = append(buf, b...)
		}
	}
	return buf
}

func writeMlck(filename string, metadata map[string]interface{}, tensors []TensorInfo) error {
	var buf []byte
	buf = append(buf, []byte("MLCK")...)
	tmp := make([]byte, 4)
	binary.LittleEndian.PutUint32(tmp, 1)
	buf = append(buf, tmp...)
	binary.LittleEndian.PutUint32(tmp, uint32(len(tensors)))
	buf = append(buf, tmp...)
	metaJSON, _ := json.Marshal(metadata)
	binary.LittleEndian.PutUint32(tmp, uint32(len(metaJSON)))
	buf = append(buf, tmp...)
	buf = append(buf, metaJSON...)
	for _, t := range tensors {
		nameBytes := []byte(t.Name)
		binary.LittleEndian.PutUint32(tmp, uint32(len(nameBytes)))
		buf = append(buf, tmp...)
		buf = append(buf, nameBytes...)
		buf = append(buf, dtypeCode(t.Dtype))
		binary.LittleEndian.PutUint32(tmp, uint32(len(t.Shape)))
		buf = append(buf, tmp...)
		for _, dim := range t.Shape {
			binary.LittleEndian.PutUint32(tmp, uint32(dim))
			buf = append(buf, tmp...)
		}
		buf = append(buf, t.Data...)
	}
	checksum := sha256.Sum256(buf)
	buf = append(buf, checksum[:]...)
	return os.WriteFile(filename, buf, 0644)
}

type MergeTensorSource struct {
	Name       string   `json:"name"`
	Sources    []string `json:"sources"`
	Resolution string   `json:"resolution"`
}

type MergeResult struct {
	OutputFile       string              `json:"output_file"`
	NumInputFiles    int                 `json:"num_input_files"`
	TotalTensors     int                 `json:"total_tensors"`
	ConflictsResolved int               `json:"conflicts_resolved"`
	ConflictStrategy string              `json:"conflict_strategy"`
	TensorSources    []MergeTensorSource `json:"tensor_sources"`
}

func mergeCheckpoints(args []string) {
	if len(args) < 3 {
		fmt.Fprintf(os.Stderr, "Usage: repro-verify merge-checkpoints <output> <file1> <file2> ... [--conflict first|last|average]\n")
		os.Exit(1)
	}
	outputFile := args[0]
	conflict := "first"
	var inputFiles []string
	for i := 1; i < len(args); i++ {
		if args[i] == "--conflict" {
			i++
			if i < len(args) { conflict = args[i] }
		} else {
			inputFiles = append(inputFiles, args[i])
		}
	}
	if len(inputFiles) < 2 {
		fmt.Fprintf(os.Stderr, "Need at least 2 input files\n")
		os.Exit(1)
	}
	type fileData struct {
		tensors  []TensorInfo
		metadata map[string]interface{}
		name     string
	}
	var files []fileData
	for _, f := range inputFiles {
		res, tensors := parseCheckpoint(f)
		if !res.Valid {
			fmt.Fprintf(os.Stderr, "Invalid input file %s: %s\n", f, res.Error)
			os.Exit(1)
		}
		files = append(files, fileData{tensors: tensors, metadata: res.Metadata, name: filepath.Base(f)})
	}
	type tensorEntry struct {
		tensors []TensorInfo
		sources []string
		order   int
	}
	tensorMap := make(map[string]*tensorEntry)
	orderCounter := 0
	for fi, fd := range files {
		for _, t := range fd.tensors {
			if e, ok := tensorMap[t.Name]; ok {
				e.tensors = append(e.tensors, t)
				e.sources = append(e.sources, files[fi].name)
			} else {
				tensorMap[t.Name] = &tensorEntry{
					tensors: []TensorInfo{t},
					sources: []string{files[fi].name},
					order:   orderCounter,
				}
				orderCounter++
			}
		}
	}
	mergedMeta := make(map[string]interface{})
	for _, fd := range files {
		for k, v := range fd.metadata {
			mergedMeta[k] = v
		}
	}
	type sortEntry struct {
		name  string
		entry *tensorEntry
	}
	var sorted []sortEntry
	for name, entry := range tensorMap {
		sorted = append(sorted, sortEntry{name, entry})
	}
	for i := 0; i < len(sorted)-1; i++ {
		for j := i + 1; j < len(sorted); j++ {
			if sorted[i].entry.order > sorted[j].entry.order {
				sorted[i], sorted[j] = sorted[j], sorted[i]
			}
		}
	}
	var mergedTensors []TensorInfo
	var tensorSources []MergeTensorSource
	conflictsResolved := 0
	for _, se := range sorted {
		e := se.entry
		var resolved TensorInfo
		var resolution string
		if len(e.tensors) == 1 {
			resolved = e.tensors[0]
			resolution = "unique"
		} else {
			conflictsResolved++
			switch conflict {
			case "first":
				resolved = e.tensors[0]
				resolution = "first"
			case "last":
				resolved = e.tensors[len(e.tensors)-1]
				resolution = "last"
			case "average":
				first := e.tensors[0]
				totalElements := 1
				for _, d := range first.Shape {
					totalElements *= d
				}
				for _, t := range e.tensors[1:] {
					te := 1
					for _, d := range t.Shape {
						te *= d
					}
					if te != totalElements || len(t.Shape) != len(first.Shape) {
						fmt.Fprintf(os.Stderr, "Shape mismatch for tensor %s during average\n", se.name)
						os.Exit(1)
					}
					for di := range first.Shape {
						if t.Shape[di] != first.Shape[di] {
							fmt.Fprintf(os.Stderr, "Shape mismatch for tensor %s during average\n", se.name)
							os.Exit(1)
						}
					}
				}
				resultDtype := first.Dtype
				for _, t := range e.tensors[1:] {
					resultDtype = promoteDtype(resultDtype, t.Dtype)
				}
				avg := make([]float64, totalElements)
				for _, t := range e.tensors {
					vals := convertToFloat64Slice(t.Data, t.Dtype, totalElements)
					for k := 0; k < totalElements; k++ {
						avg[k] += vals[k]
					}
				}
				n := float64(len(e.tensors))
				for k := range avg {
					avg[k] /= n
				}
				resolved = TensorInfo{
					Name:  se.name,
					Dtype: resultDtype,
					Shape: first.Shape,
					Data:  float64ToBytes(avg, resultDtype),
				}
				resolution = "averaged"
			}
		}
		if resolved.Name == "" {
			resolved.Name = se.name
		}
		h := sha256.Sum256(resolved.Data)
		resolved.Checksum = hex.EncodeToString(h[:])
		mergedTensors = append(mergedTensors, resolved)
		tensorSources = append(tensorSources, MergeTensorSource{
			Name:       se.name,
			Sources:    e.sources,
			Resolution: resolution,
		})
	}
	if err := writeMlck(outputFile, mergedMeta, mergedTensors); err != nil {
		fmt.Fprintf(os.Stderr, "Failed to write output: %v\n", err)
		os.Exit(1)
	}
	result := MergeResult{
		OutputFile:       outputFile,
		NumInputFiles:    len(inputFiles),
		TotalTensors:     len(mergedTensors),
		ConflictsResolved: conflictsResolved,
		ConflictStrategy: conflict,
		TensorSources:    tensorSources,
	}
	out, _ := json.MarshalIndent(result, "", "  ")
	fmt.Println(string(out))
}

type DriftTensorResult struct {
	Name           string    `json:"name"`
	StepChanges    []float64 `json:"step_changes"`
	MeanChange     float64   `json:"mean_change"`
	MaxChange      float64   `json:"max_change"`
	Convergence    string    `json:"convergence"`
	StabilityScore float64   `json:"stability_score"`
}

type DriftResult struct {
	NumSnapshots       int                 `json:"num_snapshots"`
	NumAnalyzedTensors int                 `json:"num_analyzed_tensors"`
	SkippedTensors     []string            `json:"skipped_tensors"`
	Tensors            []DriftTensorResult `json:"tensors"`
	OverallConvergence string              `json:"overall_convergence"`
}

func driftAnalysis(args []string) {
	if len(args) < 2 {
		fmt.Fprintf(os.Stderr, "Usage: repro-verify drift-analysis <file1> <file2> ... \n")
		os.Exit(1)
	}
	type fileData struct {
		tensors map[string]TensorInfo
	}
	var files []fileData
	allTensorNames := make(map[string]bool)
	for _, f := range args {
		if strings.HasPrefix(f, "--") { continue }
		res, tensors := parseCheckpoint(f)
		if !res.Valid {
			fmt.Fprintf(os.Stderr, "Invalid file %s: %s\n", f, res.Error)
			os.Exit(1)
		}
		tmap := make(map[string]TensorInfo)
		for _, t := range tensors {
			tmap[t.Name] = t
			allTensorNames[t.Name] = true
		}
		files = append(files, fileData{tensors: tmap})
	}
	if len(files) < 2 {
		fmt.Fprintf(os.Stderr, "Need at least 2 checkpoint files\n")
		os.Exit(1)
	}
	var analyzedNames []string
	var skippedNames []string
	for name := range allTensorNames {
		presentInAll := true
		for _, fd := range files {
			if _, ok := fd.tensors[name]; !ok {
				presentInAll = false
				break
			}
		}
		if !presentInAll {
			skippedNames = append(skippedNames, name)
			continue
		}
		first := files[0].tensors[name]
		sameShape := true
		for _, fd := range files[1:] {
			t := fd.tensors[name]
			if len(t.Shape) != len(first.Shape) {
				sameShape = false
				break
			}
			for di := range first.Shape {
				if t.Shape[di] != first.Shape[di] {
					sameShape = false
					break
				}
			}
			if !sameShape { break }
		}
		if !sameShape {
			skippedNames = append(skippedNames, name)
			continue
		}
		analyzedNames = append(analyzedNames, name)
	}
	if skippedNames == nil { skippedNames = []string{} }
	var tensorResults []DriftTensorResult
	convergingCount := 0
	divergingCount := 0
	for _, name := range analyzedNames {
		first := files[0].tensors[name]
		totalElements := 1
		for _, d := range first.Shape {
			totalElements *= d
		}
		var stepChanges []float64
		for i := 0; i < len(files)-1; i++ {
			tA := files[i].tensors[name]
			tB := files[i+1].tensors[name]
			valsA := convertToFloat64Slice(tA.Data, tA.Dtype, totalElements)
			valsB := convertToFloat64Slice(tB.Data, tB.Dtype, totalElements)
			sum := 0.0
			for k := 0; k < totalElements; k++ {
				sum += math.Abs(valsA[k] - valsB[k])
			}
			stepChanges = append(stepChanges, sum/float64(totalElements))
		}
		meanChange := 0.0
		maxChange := 0.0
		for _, sc := range stepChanges {
			meanChange += sc
			if sc > maxChange { maxChange = sc }
		}
		meanChange /= float64(len(stepChanges))
		convergence := "oscillating"
		if len(stepChanges) == 1 {
			convergence = "converging"
		} else {
			allDecreasing := true
			allIncreasing := true
			for i := 1; i < len(stepChanges); i++ {
				if stepChanges[i] >= stepChanges[i-1] { allDecreasing = false }
				if stepChanges[i] <= stepChanges[i-1] { allIncreasing = false }
			}
			if allDecreasing { convergence = "converging" }
			if allIncreasing { convergence = "diverging" }
		}
		stabilityScore := 0.0
		if stepChanges[0] == 0 {
			stabilityScore = 1.0
		} else {
			stabilityScore = 1.0 - (stepChanges[len(stepChanges)-1] / stepChanges[0])
			if stabilityScore < 0 { stabilityScore = 0 }
			if stabilityScore > 1 { stabilityScore = 1 }
		}
		if convergence == "converging" { convergingCount++ }
		if convergence == "diverging" { divergingCount++ }
		tensorResults = append(tensorResults, DriftTensorResult{
			Name:           name,
			StepChanges:    stepChanges,
			MeanChange:     meanChange,
			MaxChange:      maxChange,
			Convergence:    convergence,
			StabilityScore: stabilityScore,
		})
	}
	overallConvergence := "mixed"
	total := len(analyzedNames)
	if total > 0 {
		if convergingCount*2 > total { overallConvergence = "converging" }
		if divergingCount*2 > total { overallConvergence = "diverging" }
	}
	result := DriftResult{
		NumSnapshots:       len(files),
		NumAnalyzedTensors: len(analyzedNames),
		SkippedTensors:     skippedNames,
		Tensors:            tensorResults,
		OverallConvergence: overallConvergence,
	}
	out, _ := json.MarshalIndent(result, "", "  ")
	fmt.Println(string(out))
}
GOEOF

go build -o repro-verify .
