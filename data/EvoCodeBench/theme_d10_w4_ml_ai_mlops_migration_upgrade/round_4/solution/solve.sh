#!/bin/bash
set -e
cd /app

# ===============================================================
# Round 4 Solution — Observability & Governance
#
# Applies on top of Round 1+2+3 state:
#   1. Experiment Comparison endpoint
#   2. Model Version Annotations
#   3. Pipeline Validation endpoint
#   4. Serving Statistics tracking
# ===============================================================

python3 << 'PYEOF'
import os

# ============================================================
# 1. EXPERIMENT.GO: Add CompareExperiments method
# ============================================================
content = open('internal/experiment/experiment.go').read()

# Add strings import if not present
if '"strings"' not in content:
    content = content.replace(
        'import (\n\t"encoding/json"\n\t"fmt"\n\t"math"',
        'import (\n\t"encoding/json"\n\t"fmt"\n\t"math"'
    )

# Add CompareExperiments method before MetricHistory
content = content.replace(
    'func (t *Tracker) MetricHistory(',
    '''func (t *Tracker) CompareExperiments(names []string, metricName string) (map[string]interface{}, error) {
\tt.mu.RLock()
\tdefer t.mu.RUnlock()

\t// Verify all experiments exist
\tfor _, name := range names {
\t\tif _, exists := t.experiments[name]; !exists {
\t\t\treturn nil, fmt.Errorf("experiment %q not found", name)
\t\t}
\t}

\ttype expStat struct {
\t\tName  string
\t\tMean  float64
\t\tMin   float64
\t\tMax   float64
\t\tCount int
\t}

\tvar expStats []expStat
\ttotalRuns := 0

\tfor _, name := range names {
\t\texp := t.experiments[name]
\t\tvar vals []float64
\t\tfor _, run := range exp.Runs {
\t\t\tif v, ok := run.Metrics[metricName]; ok {
\t\t\t\tvals = append(vals, v)
\t\t\t}
\t\t}
\t\tif len(vals) == 0 {
\t\t\tcontinue
\t\t}
\t\tsum := 0.0
\t\tminV := vals[0]
\t\tmaxV := vals[0]
\t\tfor _, v := range vals {
\t\t\tsum += v
\t\t\tif v < minV {
\t\t\t\tminV = v
\t\t\t}
\t\t\tif v > maxV {
\t\t\t\tmaxV = v
\t\t\t}
\t\t}
\t\texpStats = append(expStats, expStat{
\t\t\tName:  name,
\t\t\tMean:  sum / float64(len(vals)),
\t\t\tMin:   minV,
\t\t\tMax:   maxV,
\t\t\tCount: len(vals),
\t\t})
\t\ttotalRuns += len(vals)
\t}

\tif len(expStats) == 0 {
\t\treturn nil, fmt.Errorf("no data for metric %q across specified experiments", metricName)
\t}

\t// Find best experiment (highest mean)
\tbestName := expStats[0].Name
\tbestMean := expStats[0].Mean
\thighestMean := expStats[0].Mean
\tlowestMean := expStats[0].Mean
\tfor _, es := range expStats[1:] {
\t\tif es.Mean > bestMean {
\t\t\tbestMean = es.Mean
\t\t\tbestName = es.Name
\t\t}
\t\tif es.Mean > highestMean {
\t\t\thighestMean = es.Mean
\t\t}
\t\tif es.Mean < lowestMean {
\t\t\tlowestMean = es.Mean
\t\t}
\t}

\t// Build experiment entries
\texpEntries := make([]map[string]interface{}, len(expStats))
\tfor i, es := range expStats {
\t\texpEntries[i] = map[string]interface{}{
\t\t\t"name":  es.Name,
\t\t\t"mean":  es.Mean,
\t\t\t"min":   es.Min,
\t\t\t"max":   es.Max,
\t\t\t"count": es.Count,
\t\t}
\t}

\tresult := map[string]interface{}{
\t\t"metric":      metricName,
\t\t"experiments": expEntries,
\t\t"best":        bestName,
\t\t"summary": map[string]interface{}{
\t\t\t"spread":           highestMean - lowestMean,
\t\t\t"experiment_count": len(expStats),
\t\t\t"total_runs":       totalRuns,
\t\t},
\t}
\treturn result, nil
}

func (t *Tracker) MetricHistory('''
)

open('internal/experiment/experiment.go', 'w').write(content)
print("experiment.go updated")

# ============================================================
# 2. REGISTRY.GO: Add Annotations field to Version + methods
# ============================================================
content = open('internal/registry/registry.go').read()

# Add "regexp" to imports
content = content.replace(
    'import (\n\t"encoding/json"\n\t"fmt"\n\t"os"\n\t"path/filepath"\n\t"sort"\n\t"sync"\n\t"time"\n)',
    'import (\n\t"encoding/json"\n\t"fmt"\n\t"os"\n\t"path/filepath"\n\t"regexp"\n\t"sort"\n\t"sync"\n\t"time"\n)'
)

# Add Annotations field to Version struct
content = content.replace(
    '''\tModelConfig map[string]interface{} `json:"model_config,omitempty"`
\tCreatedAt   time.Time              `json:"created_at"`
}''',
    '''\tModelConfig  map[string]interface{}   `json:"model_config,omitempty"`
\tAnnotations  map[string]string        `json:"annotations"`
\tCreatedAt    time.Time                `json:"created_at"`
}'''
)

# Initialize Annotations in CreateVersion
content = content.replace(
    '''\tversion := &Version{
\t\tNumber:      nextNum,
\t\tStage:       StageDevelopment,
\t\tMetrics:     metrics,
\t\tTags:        tags,
\t\tModelConfig: modelConfig,
\t\tCreatedAt:   time.Now(),
\t}''',
    '''\tversion := &Version{
\t\tNumber:      nextNum,
\t\tStage:       StageDevelopment,
\t\tMetrics:     metrics,
\t\tTags:        tags,
\t\tModelConfig: modelConfig,
\t\tAnnotations: make(map[string]string),
\t\tCreatedAt:   time.Now(),
\t}'''
)

# Add annotation key validation regex and methods before loadAll
content = content.replace(
    '// loadAll reads all model files from the data directory.',
    '''var annotationKeyRe = regexp.MustCompile(`^[a-zA-Z0-9_]+$`)

// Annotation represents a key-value annotation on a version.
type Annotation struct {
\tKey       string `json:"key"`
\tValue     string `json:"value"`
\tCreatedAt string `json:"created_at"`
}

// AddAnnotation adds a key-value annotation to a model version.
func (r *Registry) AddAnnotation(modelName string, versionNum int, key, value string) (*Annotation, error) {
\tif key == "" || !annotationKeyRe.MatchString(key) {
\t\treturn nil, fmt.Errorf("invalid annotation key: must contain only letters, digits, and underscores")
\t}

\tr.mu.Lock()
\tdefer r.mu.Unlock()

\tmodel, exists := r.models[modelName]
\tif !exists {
\t\treturn nil, fmt.Errorf("model %q not found", modelName)
\t}

\tvar version *Version
\tfor _, v := range model.Versions {
\t\tif v.Number == versionNum {
\t\t\tversion = v
\t\t\tbreak
\t\t}
\t}
\tif version == nil {
\t\treturn nil, fmt.Errorf("version %d not found for model %q", versionNum, modelName)
\t}

\tif version.Annotations == nil {
\t\tversion.Annotations = make(map[string]string)
\t}

\tif _, exists := version.Annotations[key]; exists {
\t\treturn nil, fmt.Errorf("annotation %q already exists on version %d", key, versionNum)
\t}

\tversion.Annotations[key] = value
\tnow := time.Now().UTC().Format(time.RFC3339)
\tr.saveModel(model)

\treturn &Annotation{Key: key, Value: value, CreatedAt: now}, nil
}

// GetAnnotations returns all annotations on a model version.
func (r *Registry) GetAnnotations(modelName string, versionNum int) ([]*Annotation, error) {
\tr.mu.RLock()
\tdefer r.mu.RUnlock()

\tmodel, exists := r.models[modelName]
\tif !exists {
\t\treturn nil, fmt.Errorf("model %q not found", modelName)
\t}

\tvar version *Version
\tfor _, v := range model.Versions {
\t\tif v.Number == versionNum {
\t\t\tversion = v
\t\t\tbreak
\t\t}
\t}
\tif version == nil {
\t\treturn nil, fmt.Errorf("version %d not found for model %q", versionNum, modelName)
\t}

\tvar annotations []*Annotation
\tfor k, v := range version.Annotations {
\t\tannotations = append(annotations, &Annotation{Key: k, Value: v})
\t}
\tsort.Slice(annotations, func(i, j int) bool {
\t\treturn annotations[i].Key < annotations[j].Key
\t})
\treturn annotations, nil
}

// DeleteAnnotation removes an annotation from a model version.
func (r *Registry) DeleteAnnotation(modelName string, versionNum int, key string) error {
\tr.mu.Lock()
\tdefer r.mu.Unlock()

\tmodel, exists := r.models[modelName]
\tif !exists {
\t\treturn fmt.Errorf("model %q not found", modelName)
\t}

\tvar version *Version
\tfor _, v := range model.Versions {
\t\tif v.Number == versionNum {
\t\t\tversion = v
\t\t\tbreak
\t\t}
\t}
\tif version == nil {
\t\treturn fmt.Errorf("version %d not found for model %q", versionNum, modelName)
\t}

\tif version.Annotations == nil {
\t\treturn fmt.Errorf("annotation %q not found on version %d", key, versionNum)
\t}
\tif _, exists := version.Annotations[key]; !exists {
\t\treturn fmt.Errorf("annotation %q not found on version %d", key, versionNum)
\t}

\tdelete(version.Annotations, key)
\tr.saveModel(model)
\treturn nil
}

// loadAll reads all model files from the data directory.'''
)

# Ensure loaded versions get annotations initialized (for versions loaded from disk)
content = content.replace(
    '''\t\t\tr.models[model.Name] = &model
\t\t}
\t}
\treturn nil
}''',
    '''\t\t\tfor _, v := range model.Versions {
\t\t\t\tif v.Annotations == nil {
\t\t\t\t\tv.Annotations = make(map[string]string)
\t\t\t\t}
\t\t\t}
\t\t\tr.models[model.Name] = &model
\t\t}
\t}
\treturn nil
}'''
)

open('internal/registry/registry.go', 'w').write(content)
print("registry.go updated")

# ============================================================
# 3. ENGINE.GO: Add Validate method
# ============================================================
content = open('internal/pipeline/engine.go').read()

# Add Validate method after the Execute method (before topologicalSort)
content = content.replace(
    '// topologicalSort orders steps so that dependencies are executed first.',
    '''// Validate checks a pipeline definition for structural correctness without executing.
func (e *Engine) Validate(p *Pipeline) map[string]interface{} {
\tvar errors []string
\tresult := map[string]interface{}{
\t\t"valid":           true,
\t\t"execution_order": []string{},
\t\t"step_count":      len(p.Steps),
\t\t"steps":           []interface{}{},
\t\t"errors":          []string{},
\t}

\t// Check for duplicate step names
\tnameCount := make(map[string]int)
\tfor _, s := range p.Steps {
\t\tnameCount[s.Name]++
\t}
\tfor name, count := range nameCount {
\t\tif count > 1 {
\t\t\terrors = append(errors, fmt.Sprintf("duplicate step name: %s", name))
\t\t}
\t}

\t// Build step name set
\tstepNames := make(map[string]bool)
\tfor _, s := range p.Steps {
\t\tstepNames[s.Name] = true
\t}

\t// Check for unknown dependencies
\tfor _, s := range p.Steps {
\t\tfor _, dep := range s.Dependencies {
\t\t\tif !stepNames[dep] {
\t\t\t\terrors = append(errors, fmt.Sprintf("step %q depends on unknown step %q", s.Name, dep))
\t\t\t}
\t\t}
\t}

\t// Check for unknown step types
\tfor _, s := range p.Steps {
\t\tif _, ok := e.stepExecutors[s.Type]; !ok {
\t\t\terrors = append(errors, fmt.Sprintf("unknown step type: %s", string(s.Type)))
\t\t}
\t}

\t// Check for cycles via topological sort (only if no duplicate names and no unknown deps)
\tif len(errors) == 0 {
\t\tordered, err := topologicalSort(p.Steps)
\t\tif err != nil {
\t\t\terrors = append(errors, err.Error())
\t\t} else {
\t\t\torderNames := make([]string, len(ordered))
\t\t\tfor i, s := range ordered {
\t\t\t\torderNames[i] = s.Name
\t\t\t}
\t\t\tresult["execution_order"] = orderNames
\t\t}
\t}

\t// Build steps detail
\tstepDetails := make([]interface{}, len(p.Steps))
\tfor i, s := range p.Steps {
\t\tdeps := s.Dependencies
\t\tif deps == nil {
\t\t\tdeps = []string{}
\t\t}
\t\tstepDetails[i] = map[string]interface{}{
\t\t\t"name":         s.Name,
\t\t\t"type":         string(s.Type),
\t\t\t"dependencies": deps,
\t\t}
\t}
\tresult["steps"] = stepDetails

\tif len(errors) > 0 {
\t\tresult["valid"] = false
\t\tresult["execution_order"] = []string{}
\t\tresult["errors"] = errors
\t}

\treturn result
}

// topologicalSort orders steps so that dependencies are executed first.'''
)

open('internal/pipeline/engine.go', 'w').write(content)
print("engine.go updated")

# ============================================================
# 4. SERVING.GO: Add stats tracking
# ============================================================
content = open('internal/serving/serving.go').read()

# Add "sync/atomic" is not needed, we'll use mutex. Add stats struct.
# Add ServingStats struct and ModelStats struct after InferenceResponse
content = content.replace(
    '''// Server manages model loading and inference.
type Server struct {
\tmu       sync.RWMutex
\tloaded   map[string]*LoadedModel
\tregistry *registry.Registry
}''',
    '''// ModelStats tracks per-model inference statistics.
type ModelStats struct {
\tRequests     int     `json:"requests"`
\tSuccessful   int     `json:"successful"`
\tFailed       int     `json:"failed"`
\tTotalLatency float64 `json:"-"`
\tAvgLatencyMs float64 `json:"avg_latency_ms"`
}

// ServingStats tracks global inference statistics.
type ServingStats struct {
\tmu             sync.Mutex
\tTotalRequests  int                   `json:"total_requests"`
\tSuccessful     int                   `json:"successful"`
\tFailed         int                   `json:"failed"`
\tTotalLatency   float64               `json:"-"`
\tAvgLatencyMs   float64               `json:"avg_latency_ms"`
\tModels         map[string]*ModelStats `json:"models"`
}

// NewServingStats creates a new ServingStats.
func NewServingStats() *ServingStats {
\treturn &ServingStats{
\t\tModels: make(map[string]*ModelStats),
\t}
}

// RecordSuccess records a successful inference request.
func (ss *ServingStats) RecordSuccess(modelName string, latencyMs float64) {
\tss.mu.Lock()
\tdefer ss.mu.Unlock()
\tss.TotalRequests++
\tss.Successful++
\tss.TotalLatency += latencyMs
\tif ss.Successful > 0 {
\t\tss.AvgLatencyMs = ss.TotalLatency / float64(ss.Successful)
\t}
\tms, ok := ss.Models[modelName]
\tif !ok {
\t\tms = &ModelStats{}
\t\tss.Models[modelName] = ms
\t}
\tms.Requests++
\tms.Successful++
\tms.TotalLatency += latencyMs
\tif ms.Successful > 0 {
\t\tms.AvgLatencyMs = ms.TotalLatency / float64(ms.Successful)
\t}
}

// RecordFailure records a failed inference request.
func (ss *ServingStats) RecordFailure(modelName string) {
\tss.mu.Lock()
\tdefer ss.mu.Unlock()
\tss.TotalRequests++
\tss.Failed++
\tms, ok := ss.Models[modelName]
\tif !ok {
\t\tms = &ModelStats{}
\t\tss.Models[modelName] = ms
\t}
\tms.Requests++
\tms.Failed++
}

// Reset clears all statistics.
func (ss *ServingStats) Reset() {
\tss.mu.Lock()
\tdefer ss.mu.Unlock()
\tss.TotalRequests = 0
\tss.Successful = 0
\tss.Failed = 0
\tss.TotalLatency = 0
\tss.AvgLatencyMs = 0
\tss.Models = make(map[string]*ModelStats)
}

// GetStats returns a snapshot of current statistics.
func (ss *ServingStats) GetStats() map[string]interface{} {
\tss.mu.Lock()
\tdefer ss.mu.Unlock()
\tmodels := make(map[string]interface{})
\tfor name, ms := range ss.Models {
\t\tmodels[name] = map[string]interface{}{
\t\t\t"requests":       ms.Requests,
\t\t\t"successful":     ms.Successful,
\t\t\t"failed":         ms.Failed,
\t\t\t"avg_latency_ms": ms.AvgLatencyMs,
\t\t}
\t}
\treturn map[string]interface{}{
\t\t"total_requests": ss.TotalRequests,
\t\t"successful":     ss.Successful,
\t\t"failed":         ss.Failed,
\t\t"avg_latency_ms": ss.AvgLatencyMs,
\t\t"models":         models,
\t}
}

// Server manages model loading and inference.
type Server struct {
\tmu       sync.RWMutex
\tloaded   map[string]*LoadedModel
\tregistry *registry.Registry
\tStats    *ServingStats
}'''
)

# Update NewServer to initialize Stats
content = content.replace(
    '''func NewServer(reg *registry.Registry) *Server {
\treturn &Server{
\t\tloaded:   make(map[string]*LoadedModel),
\t\tregistry: reg,
\t}
}''',
    '''func NewServer(reg *registry.Registry) *Server {
\treturn &Server{
\t\tloaded:   make(map[string]*LoadedModel),
\t\tregistry: reg,
\t\tStats:    NewServingStats(),
\t}
}'''
)

# Modify Infer to track stats - after Round 1, Version is loaded.VersionNum
content = content.replace(
    '''func (s *Server) Infer(req *InferenceRequest) (*InferenceResponse, error) {
\tstart := time.Now()

\ts.mu.RLock()
\tloaded, exists := s.loaded[req.ModelName]
\ts.mu.RUnlock()

\tif !exists {
\t\treturn nil, fmt.Errorf("model %q is not loaded for serving", req.ModelName)
\t}

\tpredictions, err := computePrediction(loaded.ModelConfig, req.Input)
\tif err != nil {
\t\treturn nil, fmt.Errorf("inference error: %w", err)
\t}

\tlatency := float64(time.Since(start).Microseconds()) / 1000.0

\treturn &InferenceResponse{
\t\tModelName:   req.ModelName,
\t\tVersion:     loaded.VersionNum,
\t\tPredictions: predictions,
\t\tLatencyMs:   latency,
\t}, nil
}''',
    '''func (s *Server) Infer(req *InferenceRequest) (*InferenceResponse, error) {
\tstart := time.Now()

\ts.mu.RLock()
\tloaded, exists := s.loaded[req.ModelName]
\ts.mu.RUnlock()

\tif !exists {
\t\ts.Stats.RecordFailure(req.ModelName)
\t\treturn nil, fmt.Errorf("model %q is not loaded for serving", req.ModelName)
\t}

\tpredictions, err := computePrediction(loaded.ModelConfig, req.Input)
\tif err != nil {
\t\ts.Stats.RecordFailure(req.ModelName)
\t\treturn nil, fmt.Errorf("inference error: %w", err)
\t}

\tlatency := float64(time.Since(start).Microseconds()) / 1000.0
\ts.Stats.RecordSuccess(req.ModelName, latency)

\treturn &InferenceResponse{
\t\tModelName:   req.ModelName,
\t\tVersion:     loaded.VersionNum,
\t\tPredictions: predictions,
\t\tLatencyMs:   latency,
\t}, nil
}'''
)

open('internal/serving/serving.go', 'w').write(content)
print("serving.go updated")

# ============================================================
# 5. HANDLERS.GO: Add all new handlers
# ============================================================
content = open('internal/api/handlers.go').read()

# Add "regexp" to imports if not present
if '"regexp"' not in content:
    content = content.replace(
        '\t"strings"\n\t"time"',
        '\t"regexp"\n\t"strings"\n\t"time"'
    )

# Add new handlers before the Helpers section (which now has Round 3 handlers before it)
new_handlers = """
// --- Experiment Comparison Handler ---

func (h *Handlers) CompareExperiments(w http.ResponseWriter, r *http.Request) {
\texperimentsStr := r.URL.Query().Get("experiments")
\tmetricName := r.URL.Query().Get("metric")

\tif metricName == "" {
\t\twriteError(w, http.StatusBadRequest, "metric query parameter is required")
\t\treturn
\t}

\tif experimentsStr == "" {
\t\twriteError(w, http.StatusBadRequest, "experiments query parameter is required")
\t\treturn
\t}

\tnames := strings.Split(experimentsStr, ",")
\tfor i := range names {
\t\tnames[i] = strings.TrimSpace(names[i])
\t}
\tif len(names) < 2 {
\t\twriteError(w, http.StatusBadRequest, "at least 2 experiment names are required")
\t\treturn
\t}

\tresult, err := h.Experiment.CompareExperiments(names, metricName)
\tif err != nil {
\t\terrMsg := err.Error()
\t\tif strings.Contains(errMsg, "not found") {
\t\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\t\treturn
\t\t}
\t\tif strings.Contains(errMsg, "no data") {
\t\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\t\treturn
\t\t}
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, result)
}

// --- Model Version Annotation Handlers ---

var annotationKeyRegex = regexp.MustCompile(`^[a-zA-Z0-9_]+$`)

func (h *Handlers) AddAnnotation(w http.ResponseWriter, r *http.Request) {
\tmodelName := r.PathValue("name")
\tnumStr := r.PathValue("num")
\tnum, err := strconv.Atoi(numStr)
\tif err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid version number: %v", err)
\t\treturn
\t}

\tvar req struct {
\t\tKey   string `json:"key"`
\t\tValue string `json:"value"`
\t}
\tif err := json.NewDecoder(r.Body).Decode(&req); err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid request body: %v", err)
\t\treturn
\t}

\tif req.Key == "" || !annotationKeyRegex.MatchString(req.Key) {
\t\twriteError(w, http.StatusBadRequest, "invalid annotation key: must contain only letters, digits, and underscores")
\t\treturn
\t}

\tannotation, err := h.Registry.AddAnnotation(modelName, num, req.Key, req.Value)
\tif err != nil {
\t\terrMsg := err.Error()
\t\tif strings.Contains(errMsg, "not found") {
\t\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\t\treturn
\t\t}
\t\tif strings.Contains(errMsg, "already exists") {
\t\t\twriteError(w, http.StatusConflict, "%v", err)
\t\t\treturn
\t\t}
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusCreated, annotation)
}

func (h *Handlers) GetAnnotations(w http.ResponseWriter, r *http.Request) {
\tmodelName := r.PathValue("name")
\tnumStr := r.PathValue("num")
\tnum, err := strconv.Atoi(numStr)
\tif err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid version number: %v", err)
\t\treturn
\t}

\tannotations, err := h.Registry.GetAnnotations(modelName, num)
\tif err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}

\tif annotations == nil {
\t\tannotations = []*registry.Annotation{}
\t}
\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"annotations": annotations,
\t\t"count":       len(annotations),
\t})
}

func (h *Handlers) DeleteAnnotation(w http.ResponseWriter, r *http.Request) {
\tmodelName := r.PathValue("name")
\tnumStr := r.PathValue("num")
\tnum, err := strconv.Atoi(numStr)
\tif err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid version number: %v", err)
\t\treturn
\t}
\tkey := r.PathValue("key")

\tif err := h.Registry.DeleteAnnotation(modelName, num, key); err != nil {
\t\terrMsg := err.Error()
\t\tif strings.Contains(errMsg, "not found") {
\t\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\t\treturn
\t\t}
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
}

// --- Pipeline Validation Handler ---

func (h *Handlers) ValidatePipeline(w http.ResponseWriter, r *http.Request) {
\tvar req struct {
\t\tPipeline *pipeline.Pipeline     `json:"pipeline"`
\t\tInput    map[string]interface{} `json:"input"`
\t}
\tif err := json.NewDecoder(r.Body).Decode(&req); err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid request body: %v", err)
\t\treturn
\t}
\tif req.Pipeline == nil || len(req.Pipeline.Steps) == 0 {
\t\twriteError(w, http.StatusBadRequest, "pipeline with at least one step is required")
\t\treturn
\t}

\tresult := h.Pipeline.Validate(req.Pipeline)
\twriteJSON(w, http.StatusOK, result)
}

// --- Serving Stats Handlers ---

func (h *Handlers) GetServingStats(w http.ResponseWriter, r *http.Request) {
\tstats := h.Serving.Stats.GetStats()
\twriteJSON(w, http.StatusOK, stats)
}

func (h *Handlers) ResetServingStats(w http.ResponseWriter, r *http.Request) {
\th.Serving.Stats.Reset()
\twriteJSON(w, http.StatusOK, map[string]string{"status": "reset"})
}
"""

content = content.replace('// --- Helpers ---', new_handlers + '\n// --- Helpers ---')

# Modify BatchInfer handler to track stats for each request
# The current BatchInfer handler calls h.Serving.Infer which now auto-tracks stats.
# However, skipped requests should NOT count. The Infer method already handles
# success/failure tracking. For skipped requests, we don't call Infer so they won't count.
# This is correct behavior per the spec.

open('internal/api/handlers.go', 'w').write(content)
print("handlers.go updated")

# ============================================================
# 6. ROUTER.GO: Add new routes
# ============================================================
content = open('internal/api/router.go').read()

# Add experiment comparison route before the experiment name route
content = content.replace(
    '\tmux.HandleFunc("GET /api/v1/experiments/{name}", h.GetExperiment)',
    '\tmux.HandleFunc("GET /api/v1/experiments/compare", h.CompareExperiments)\n\tmux.HandleFunc("GET /api/v1/experiments/{name}", h.GetExperiment)'
)

# Add annotation routes after the version promote route
content = content.replace(
    '\tmux.HandleFunc("GET /api/v1/models/{name}/versions/compare", h.CompareVersions)',
    '\tmux.HandleFunc("GET /api/v1/models/{name}/versions/compare", h.CompareVersions)\n\tmux.HandleFunc("POST /api/v1/models/{name}/versions/{num}/annotations", h.AddAnnotation)\n\tmux.HandleFunc("GET /api/v1/models/{name}/versions/{num}/annotations", h.GetAnnotations)\n\tmux.HandleFunc("DELETE /api/v1/models/{name}/versions/{num}/annotations/{key}", h.DeleteAnnotation)'
)

# Add pipeline validation route before execute
content = content.replace(
    '\tmux.HandleFunc("POST /api/v1/pipelines/execute", h.ExecutePipeline)',
    '\tmux.HandleFunc("POST /api/v1/pipelines/validate", h.ValidatePipeline)\n\tmux.HandleFunc("POST /api/v1/pipelines/execute", h.ExecutePipeline)'
)

# Add serving stats routes
content = content.replace(
    '\tmux.HandleFunc("POST /api/v1/serving/infer", h.Infer)',
    '\tmux.HandleFunc("POST /api/v1/serving/infer", h.Infer)\n\tmux.HandleFunc("GET /api/v1/serving/stats", h.GetServingStats)\n\tmux.HandleFunc("POST /api/v1/serving/stats/reset", h.ResetServingStats)'
)

open('internal/api/router.go', 'w').write(content)
print("router.go updated")

print("All Round 4 Python modifications applied successfully.")
PYEOF

go build -o gomlops .
echo "All Round 4 changes applied successfully."
