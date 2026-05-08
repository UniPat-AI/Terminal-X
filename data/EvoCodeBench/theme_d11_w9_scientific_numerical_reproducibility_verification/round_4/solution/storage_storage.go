package storage

import (
	"bytes"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"

	"numeriforge/engine"
)

// StoredResult is the on-disk representation of an experiment result.
type StoredResult struct {
	ID             string             `json:"id"`
	ExperimentName string             `json:"experiment_name"`
	Timestamp      time.Time          `json:"timestamp"`
	Parameters     []engine.Parameter `json:"parameters"`
	Values         []float64          `json:"values"`
	Labels         []string           `json:"labels"`
	Metadata       map[string]string  `json:"metadata"`
	Checksum       string             `json:"checksum,omitempty"`
}

// Store manages experiment result persistence.
type Store struct {
	BaseDir string
}

// NewStore creates a store at the given directory.
func NewStore(baseDir string) (*Store, error) {
	if err := os.MkdirAll(baseDir, 0755); err != nil {
		return nil, fmt.Errorf("cannot create store directory: %w", err)
	}
	return &Store{BaseDir: baseDir}, nil
}

// computeCanonicalChecksum computes SHA-256 of canonical float representation.
func computeCanonicalChecksum(values []float64) string {
	var canonical string
	for i, v := range values {
		if i > 0 {
			canonical += "\n"
		}
		canonical += fmt.Sprintf("%.17e", v)
	}
	hash := sha256.Sum256([]byte(canonical))
	return hex.EncodeToString(hash[:])
}

// Save persists an experiment result to disk.
func (s *Store) Save(result *engine.Result) (string, error) {
	id := fmt.Sprintf("%s_%s", result.ExperimentName, result.Timestamp.Format("20060102_150405"))

	checksum := computeCanonicalChecksum(result.Values)

	if result.Metadata == nil {
		result.Metadata = make(map[string]string)
	}
	result.Metadata["values_checksum"] = checksum

	stored := StoredResult{
		ID:             id,
		ExperimentName: result.ExperimentName,
		Timestamp:      result.Timestamp,
		Parameters:     result.Parameters,
		Values:         result.Values,
		Labels:         result.Labels,
		Metadata:       result.Metadata,
		Checksum:       checksum,
	}

	data, err := marshalStoredResult(stored)
	if err != nil {
		return "", fmt.Errorf("marshal error: %w", err)
	}

	resultDir := filepath.Join(s.BaseDir, result.ExperimentName)
	if err := os.MkdirAll(resultDir, 0755); err != nil {
		return "", fmt.Errorf("cannot create result directory: %w", err)
	}

	path := filepath.Join(resultDir, id+".json")
	if err := os.WriteFile(path, data, 0644); err != nil {
		return "", fmt.Errorf("write error: %w", err)
	}

	// Update index
	if err := s.updateIndex(id, result.ExperimentName, result.Timestamp); err != nil {
		return "", fmt.Errorf("index update error: %w", err)
	}

	return id, nil
}

// marshalStoredResult handles JSON marshalling including NaN/Inf values.
func marshalStoredResult(sr StoredResult) ([]byte, error) {
	hasSpecial := false
	for _, v := range sr.Values {
		if math.IsNaN(v) || math.IsInf(v, 0) {
			hasSpecial = true
			break
		}
	}
	if !hasSpecial {
		return json.MarshalIndent(sr, "", "  ")
	}

	// Replace special values with placeholders for marshalling
	origValues := sr.Values
	sr.Values = make([]float64, len(origValues))
	copy(sr.Values, origValues)
	for i := range sr.Values {
		if math.IsNaN(sr.Values[i]) || math.IsInf(sr.Values[i], 0) {
			sr.Values[i] = 0 // placeholder
		}
	}

	data, err := json.MarshalIndent(sr, "", "  ")
	if err != nil {
		return nil, err
	}

	// Now fix up the values array in the JSON output
	// This is done by rebuilding the values manually
	result := string(data)
	valuesJSON := buildValuesJSON(origValues)
	// Find and replace the values array
	re := regexp.MustCompile(`"values":\s*\[[^\]]*\]`)
	result = re.ReplaceAllString(result, `"values": `+valuesJSON)

	return []byte(result), nil
}

func buildValuesJSON(values []float64) string {
	var parts []string
	for _, v := range values {
		if math.IsNaN(v) {
			parts = append(parts, "NaN")
		} else if math.IsInf(v, 1) {
			parts = append(parts, "Infinity")
		} else if math.IsInf(v, -1) {
			parts = append(parts, "-Infinity")
		} else {
			parts = append(parts, strconv.FormatFloat(v, 'e', 15, 64))
		}
	}
	return "[" + strings.Join(parts, ", ") + "]"
}

// sanitizeJSON replaces non-standard JSON float tokens (NaN, Infinity, -Infinity)
// with string placeholders so standard json.Unmarshal can parse the data.
func sanitizeJSON(data []byte) []byte {
	// Order matters: replace -Infinity before Infinity to avoid partial matches
	data = bytes.ReplaceAll(data, []byte("-Infinity"), []byte(`"__NEG_INF__"`))
	data = bytes.ReplaceAll(data, []byte("Infinity"), []byte(`"__POS_INF__"`))
	data = bytes.ReplaceAll(data, []byte("NaN"), []byte(`"__NAN__"`))
	return data
}

// rawStoredResult is used for intermediate unmarshalling to handle NaN/Inf.
type rawStoredResult struct {
	ID             string             `json:"id"`
	ExperimentName string             `json:"experiment_name"`
	Timestamp      time.Time          `json:"timestamp"`
	Parameters     []engine.Parameter `json:"parameters"`
	Values         []json.RawMessage  `json:"values"`
	Labels         []string           `json:"labels"`
	Metadata       map[string]string  `json:"metadata"`
	Checksum       string             `json:"checksum,omitempty"`
}

func parseFloatValue(raw json.RawMessage) (float64, error) {
	s := strings.TrimSpace(string(raw))
	// Remove surrounding quotes if present
	if len(s) >= 2 && s[0] == '"' && s[len(s)-1] == '"' {
		s = s[1 : len(s)-1]
	}
	switch s {
	case "__NAN__":
		return math.NaN(), nil
	case "__POS_INF__":
		return math.Inf(1), nil
	case "__NEG_INF__":
		return math.Inf(-1), nil
	default:
		return strconv.ParseFloat(s, 64)
	}
}

// Load reads a stored result by ID.
func (s *Store) Load(id string) (*StoredResult, error) {
	var resultPath string
	err := filepath.Walk(s.BaseDir, func(path string, info os.FileInfo, err error) error {
		if err != nil {
			return err
		}
		if !info.IsDir() && strings.TrimSuffix(info.Name(), ".json") == id {
			resultPath = path
			return filepath.SkipAll
		}
		return nil
	})
	if err != nil {
		return nil, err
	}
	if resultPath == "" {
		return nil, fmt.Errorf("result not found: %s", id)
	}

	data, err := os.ReadFile(resultPath)
	if err != nil {
		return nil, fmt.Errorf("read error: %w", err)
	}

	// Sanitize non-standard JSON float tokens
	data = sanitizeJSON(data)

	var raw rawStoredResult
	if err := json.Unmarshal(data, &raw); err != nil {
		return nil, fmt.Errorf("unmarshal error: %w", err)
	}

	stored := StoredResult{
		ID:             raw.ID,
		ExperimentName: raw.ExperimentName,
		Timestamp:      raw.Timestamp,
		Parameters:     raw.Parameters,
		Labels:         raw.Labels,
		Metadata:       raw.Metadata,
		Checksum:       raw.Checksum,
	}

	stored.Values = make([]float64, len(raw.Values))
	for i, rv := range raw.Values {
		v, err := parseFloatValue(rv)
		if err != nil {
			return nil, fmt.Errorf("parse value[%d] error: %w", i, err)
		}
		stored.Values[i] = v
	}

	return &stored, nil
}

// ListResults returns all stored result IDs, optionally filtered by experiment name.
func (s *Store) ListResults(experimentFilter string) ([]IndexEntry, error) {
	index, err := s.readIndex()
	if err != nil {
		return nil, err
	}

	if experimentFilter == "" {
		return index, nil
	}

	var filtered []IndexEntry
	for _, entry := range index {
		if entry.ExperimentName == experimentFilter {
			filtered = append(filtered, entry)
		}
	}
	return filtered, nil
}

// Verify checks result integrity by recomputing and comparing checksums.
func (s *Store) Verify(id string) (bool, string, error) {
	stored, err := s.Load(id)
	if err != nil {
		return false, "", err
	}

	if stored.Checksum == "" {
		return false, "NO_CHECKSUM", nil
	}

	computed := computeCanonicalChecksum(stored.Values)
	if computed == stored.Checksum {
		return true, "VERIFIED", nil
	}
	return false, fmt.Sprintf("CORRUPTED (expected=%s, computed=%s)", stored.Checksum, computed), nil
}

// checkEnvironmentMismatch compares stored environment metadata with current environment.
// Returns a list of warning strings for any mismatched fields.
func checkEnvironmentMismatch(stored *StoredResult) []string {
	currentEnv := engine.CaptureEnvironment()
	var warnings []string

	envFields := map[string]struct {
		stored  string
		current string
	}{
		"env_go_version": {stored.Metadata["env_go_version"], currentEnv.GoVersion},
		"env_os":         {stored.Metadata["env_os"], currentEnv.OS},
		"env_arch":       {stored.Metadata["env_arch"], currentEnv.Arch},
		"env_hostname":   {stored.Metadata["env_hostname"], currentEnv.Hostname},
	}

	for field, vals := range envFields {
		if vals.stored != "" && vals.stored != vals.current {
			warnings = append(warnings, fmt.Sprintf("ENV_MISMATCH: %s stored=%s current=%s", field, vals.stored, vals.current))
		}
	}

	return warnings
}

// AuditResult re-executes a stored experiment and verifies exact reproducibility.
// It first verifies checksum integrity, then re-runs the experiment with the stored
// parameters and seed, and compares values using exact bit-level equality.
// Returns: (pass bool, detail string, warnings []string, err error)
func (s *Store) AuditResult(id string) (bool, string, []string, error) {
	// Step 1: Verify checksum integrity
	ok, msg, err := s.Verify(id)
	if err != nil {
		return false, "", nil, err
	}
	if !ok {
		return false, fmt.Sprintf("checksum verification failed: %s", msg), nil, nil
	}

	// Step 2: Load the stored result
	stored, err := s.Load(id)
	if err != nil {
		return false, "", nil, err
	}

	// Step 3: Check environment mismatch and collect warnings
	warnings := checkEnvironmentMismatch(stored)

	// Step 4: Get the experiment function from the registry
	fn, err := engine.Get(stored.ExperimentName)
	if err != nil {
		return false, "", warnings, fmt.Errorf("cannot find experiment %s: %w", stored.ExperimentName, err)
	}

	// Step 5: Reconstruct parameters including seed
	params := make([]engine.Parameter, len(stored.Parameters))
	copy(params, stored.Parameters)

	// Check if seed is already in params
	hasSeedParam := false
	for _, p := range params {
		if p.Name == "seed" {
			hasSeedParam = true
			break
		}
	}

	// If seed is not in params, check metadata
	if !hasSeedParam {
		if seedStr, ok := stored.Metadata["seed"]; ok && seedStr != "" {
			seedVal, err := strconv.ParseInt(seedStr, 10, 64)
			if err == nil {
				params = append(params, engine.Parameter{Name: "seed", Value: float64(seedVal)})
			}
		}
	}

	// Step 6: Re-execute the experiment
	reResult, err := fn(stored.ExperimentName, params)
	if err != nil {
		return false, "", warnings, fmt.Errorf("re-execution failed: %w", err)
	}

	// Step 7: Compare values exactly
	if len(stored.Values) != len(reResult.Values) {
		detail := fmt.Sprintf("value count mismatch: stored=%d, re-executed=%d",
			len(stored.Values), len(reResult.Values))
		return false, detail, warnings, nil
	}

	var divergences []string
	allMatch := true
	for i := 0; i < len(stored.Values); i++ {
		if stored.Values[i] != reResult.Values[i] {
			allMatch = false
			label := fmt.Sprintf("value[%d]", i)
			if i < len(stored.Labels) {
				label = stored.Labels[i]
			}
			divergences = append(divergences,
				fmt.Sprintf("  %s: stored=%.17e re-executed=%.17e", label, stored.Values[i], reResult.Values[i]))
		}
	}

	if allMatch {
		return true, "", warnings, nil
	}

	detail := fmt.Sprintf("value divergence detected (%d of %d values differ):\n%s",
		len(divergences), len(stored.Values), strings.Join(divergences, "\n"))
	return false, detail, warnings, nil
}

// IndexEntry represents one line in the result index.
type IndexEntry struct {
	ID             string
	ExperimentName string
	Timestamp      time.Time
}

func (s *Store) indexPath() string {
	return filepath.Join(s.BaseDir, "index.txt")
}

func (s *Store) updateIndex(id, experimentName string, timestamp time.Time) error {
	f, err := os.OpenFile(s.indexPath(), os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0644)
	if err != nil {
		return err
	}
	defer f.Close()

	_, err = fmt.Fprintf(f, "%s|%s|%s\n", id, experimentName, timestamp.Format(time.RFC3339))
	return err
}

func (s *Store) readIndex() ([]IndexEntry, error) {
	data, err := os.ReadFile(s.indexPath())
	if err != nil {
		if os.IsNotExist(err) {
			return nil, nil
		}
		return nil, err
	}

	var entries []IndexEntry
	for _, line := range strings.Split(strings.TrimSpace(string(data)), "\n") {
		if line == "" {
			continue
		}
		parts := strings.SplitN(line, "|", 3)
		if len(parts) != 3 {
			continue
		}
		ts, _ := time.Parse(time.RFC3339, parts[2])
		entries = append(entries, IndexEntry{
			ID:             parts[0],
			ExperimentName: parts[1],
			Timestamp:      ts,
		})
	}

	sort.Slice(entries, func(i, j int) bool {
		return entries[i].Timestamp.Before(entries[j].Timestamp)
	})

	return entries, nil
}
