#!/bin/bash
set -e
cd /app

# ===============================================================
# Round 6 Solution — Conflict + Extension (9 items)
#
# Applies on top of Round 1+2+3+4+5 state:
#   Conflicts:
#     1. Mean aggregation -> trimmed mean when count >= 4
#     2. CSV export -> header row + line-per-value format
#     3. Annotation keys case-insensitive (lowercase normalization)
#     4. Model version tags deduplicated and sorted
#   Extensions:
#     5. Model version diff endpoint (null for missing metrics)
#     6. Serving health check endpoint
#     7. Experiment metric correlation endpoint
#     8. Pipeline execution history (record + list)
#     9. Model version rollback endpoint
# ===============================================================

python3 << 'PYEOF'
import os, math

# ============================================================
# 1. EXPERIMENT.GO: Mean aggregation becomes trimmed mean
#    + Add ComputeCorrelation method
# ============================================================
content = open('internal/experiment/experiment.go').read()

# Add "math" import if not present
if '"math"' not in content:
    content = content.replace(
        'import (\n\t"encoding/json"\n\t"fmt"',
        'import (\n\t"encoding/json"\n\t"fmt"\n\t"math"'
    )

# Replace mean case with trimmed mean logic
content = content.replace(
    '''\tcase "mean":
\t\tsum := 0.0
\t\tfor _, v := range values {
\t\t\tsum += v
\t\t}
\t\treturn sum / float64(len(values)), len(values), runIDs, nil''',
    '''\tcase "mean":
\t\tif len(values) >= 4 {
\t\t\ttrimmed := sortedCopy(values)
\t\t\ttrimmed = trimmed[1 : len(trimmed)-1]
\t\t\tsum := 0.0
\t\t\tfor _, v := range trimmed {
\t\t\t\tsum += v
\t\t\t}
\t\t\treturn sum / float64(len(trimmed)), len(values), runIDs, nil
\t\t}
\t\tsum := 0.0
\t\tfor _, v := range values {
\t\t\tsum += v
\t\t}
\t\treturn sum / float64(len(values)), len(values), runIDs, nil'''
)

# Add ComputeCorrelation method before CloneExperiment
content = content.replace(
    'func (t *Tracker) CloneExperiment(',
    '''func (t *Tracker) ComputeCorrelation(experimentName, metricX, metricY string) (float64, int, error) {
\tt.mu.RLock()
\tdefer t.mu.RUnlock()

\texp, exists := t.experiments[experimentName]
\tif !exists {
\t\treturn 0, 0, fmt.Errorf("experiment %q not found", experimentName)
\t}

\tvar xVals, yVals []float64
\tfor _, run := range exp.Runs {
\t\txv, xOk := run.Metrics[metricX]
\t\tyv, yOk := run.Metrics[metricY]
\t\tif xOk && yOk {
\t\t\txVals = append(xVals, xv)
\t\t\tyVals = append(yVals, yv)
\t\t}
\t}

\tcount := len(xVals)
\tif count < 2 {
\t\treturn 0, count, fmt.Errorf("need at least 2 runs with both metrics, got %d", count)
\t}

\t// Compute means
\txMean, yMean := 0.0, 0.0
\tfor i := 0; i < count; i++ {
\t\txMean += xVals[i]
\t\tyMean += yVals[i]
\t}
\txMean /= float64(count)
\tyMean /= float64(count)

\t// Compute Pearson r
\tvar sumXY, sumX2, sumY2 float64
\tfor i := 0; i < count; i++ {
\t\tdx := xVals[i] - xMean
\t\tdy := yVals[i] - yMean
\t\tsumXY += dx * dy
\t\tsumX2 += dx * dx
\t\tsumY2 += dy * dy
\t}

\tif sumX2 == 0 || sumY2 == 0 {
\t\treturn 0, count, nil
\t}

\tr := sumXY / math.Sqrt(sumX2*sumY2)
\t// Round to 4 decimal places
\tr = math.Round(r*10000) / 10000
\treturn r, count, nil
}

func (t *Tracker) CloneExperiment('''
)

open('internal/experiment/experiment.go', 'w').write(content)
print("experiment.go updated")

# ============================================================
# 2. STEPS.GO: CSV export adds header row
# ============================================================
content = open('internal/pipeline/steps.go').read()

content = content.replace(
    '''\tcase "csv":
\t\tdata, ok := input["data"].([]interface{})
\t\tif !ok {
\t\t\treturn map[string]interface{}{"format": "csv", "content": ""}, nil
\t\t}
\t\tcsv := ""
\t\tfor i, v := range data {
\t\t\tif i > 0 {
\t\t\t\tcsv += ","
\t\t\t}
\t\t\tcsv += fmt.Sprintf("%v", v)
\t\t}
\t\treturn map[string]interface{}{
\t\t\t"format":  "csv",
\t\t\t"content": csv,
\t\t\t"data":    data,
\t\t}, nil''',
    '''\tcase "csv":
\t\tdata, ok := input["data"].([]interface{})
\t\tif !ok {
\t\t\treturn map[string]interface{}{"format": "csv", "content": ""}, nil
\t\t}
\t\tcsv := "index,value"
\t\tfor i, v := range data {
\t\t\tcsv += fmt.Sprintf("\\n%d,%v", i, v)
\t\t}
\t\treturn map[string]interface{}{
\t\t\t"format":  "csv",
\t\t\t"content": csv,
\t\t\t"data":    data,
\t\t}, nil'''
)

open('internal/pipeline/steps.go', 'w').write(content)
print("steps.go updated")

# ============================================================
# 3. REGISTRY.GO: Annotation keys case-insensitive
#    + Model version tags deduplicated/sorted
#    + Model version rollback method
# ============================================================
content = open('internal/registry/registry.go').read()

# Add "strings" import if not present
if '"strings"' not in content:
    content = content.replace(
        'import (\n\t"encoding/json"\n\t"fmt"\n\t"os"\n\t"path/filepath"\n\t"regexp"\n\t"sort"\n\t"sync"\n\t"time"\n)',
        'import (\n\t"encoding/json"\n\t"fmt"\n\t"os"\n\t"path/filepath"\n\t"regexp"\n\t"sort"\n\t"strings"\n\t"sync"\n\t"time"\n)'
    )

# --- 3a. Case-insensitive annotation keys ---
# Modify AddAnnotation: normalize key to lowercase
content = content.replace(
    '''// AddAnnotation adds a key-value annotation to a model version.
func (r *Registry) AddAnnotation(modelName string, versionNum int, key, value string) (*Annotation, error) {
\tif key == "" || !annotationKeyRe.MatchString(key) {
\t\treturn nil, fmt.Errorf("invalid annotation key: must contain only letters, digits, and underscores")
\t}''',
    '''// AddAnnotation adds a key-value annotation to a model version.
func (r *Registry) AddAnnotation(modelName string, versionNum int, key, value string) (*Annotation, error) {
\tif key == "" || !annotationKeyRe.MatchString(key) {
\t\treturn nil, fmt.Errorf("invalid annotation key: must contain only letters, digits, and underscores")
\t}
\tkey = strings.ToLower(key)'''
)

# Modify DeleteAnnotation: normalize key to lowercase
content = content.replace(
    '''// DeleteAnnotation removes an annotation from a model version.
func (r *Registry) DeleteAnnotation(modelName string, versionNum int, key string) error {
\tr.mu.Lock()
\tdefer r.mu.Unlock()''',
    '''// DeleteAnnotation removes an annotation from a model version.
func (r *Registry) DeleteAnnotation(modelName string, versionNum int, key string) error {
\tkey = strings.ToLower(key)
\tr.mu.Lock()
\tdefer r.mu.Unlock()'''
)

# --- 3b. Deduplicate and sort tags in CreateVersion ---
# After R5, CreateVersion initializes Lineage. We add tag dedup/sort before version creation.
content = content.replace(
    '''\tversion := &Version{
\t\tNumber:      nextNum,
\t\tStage:       StageDevelopment,
\t\tMetrics:     metrics,
\t\tTags:        tags,
\t\tModelConfig: modelConfig,
\t\tAnnotations: make(map[string]string),
\t\tLineage:     make([]*PromotionRecord, 0),
\t\tCreatedAt:   time.Now(),
\t}''',
    '''\t// Deduplicate and sort tags
\tif len(tags) > 0 {
\t\tseen := make(map[string]bool)
\t\tunique := make([]string, 0, len(tags))
\t\tfor _, t := range tags {
\t\t\tif !seen[t] {
\t\t\t\tseen[t] = true
\t\t\t\tunique = append(unique, t)
\t\t\t}
\t\t}
\t\tsort.Strings(unique)
\t\ttags = unique
\t}

\tversion := &Version{
\t\tNumber:      nextNum,
\t\tStage:       StageDevelopment,
\t\tMetrics:     metrics,
\t\tTags:        tags,
\t\tModelConfig: modelConfig,
\t\tAnnotations: make(map[string]string),
\t\tLineage:     make([]*PromotionRecord, 0),
\t\tCreatedAt:   time.Now(),
\t}'''
)

# --- 3c. Add Rollback method before annotationKeyRe ---
content = content.replace(
    'var annotationKeyRe = regexp.MustCompile',
    '''// RollbackVersion restores a version to its initial state (development stage, no lineage).
func (r *Registry) RollbackVersion(modelName string, versionNum int) error {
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

\tversion.Stage = StageDevelopment
\tversion.Lineage = make([]*PromotionRecord, 0)
\tversion.DemotedBy = 0
\tmodel.UpdatedAt = time.Now()
\treturn r.saveModel(model)
}

var annotationKeyRe = regexp.MustCompile'''
)

open('internal/registry/registry.go', 'w').write(content)
print("registry.go updated")

# ============================================================
# 4. SERVING.GO: Add HealthCheck method
# ============================================================
content = open('internal/serving/serving.go').read()

# Add HealthCheck method after ListLoaded
content = content.replace(
    '// computePrediction evaluates a model against input data.',
    '''// HealthCheck verifies a loaded model's status against the registry.
func (s *Server) HealthCheck(modelName string) (map[string]interface{}, error) {
\ts.mu.RLock()
\tloaded, exists := s.loaded[modelName]
\ts.mu.RUnlock()

\tif !exists {
\t\treturn nil, fmt.Errorf("model %q is not loaded for serving", modelName)
\t}

\tresult := map[string]interface{}{
\t\t"model_name":     modelName,
\t\t"loaded_version": loaded.VersionNum,
\t\t"loaded_stage":   string(loaded.Stage),
\t}

\t// Check registry state
\tregVersion, err := s.registry.GetVersion(modelName, loaded.VersionNum)
\tif err != nil {
\t\tresult["status"] = "orphaned"
\t\tresult["registry_stage"] = "unknown"
\t\tresult["stage_match"] = false
\t\treturn result, nil
\t}

\tregistryStage := string(regVersion.Stage)
\tresult["registry_stage"] = registryStage
\tstageMatch := string(loaded.Stage) == registryStage
\tresult["stage_match"] = stageMatch
\tif stageMatch {
\t\tresult["status"] = "healthy"
\t} else {
\t\tresult["status"] = "stale"
\t}

\treturn result, nil
}

// computePrediction evaluates a model against input data.'''
)

open('internal/serving/serving.go', 'w').write(content)
print("serving.go updated")

# ============================================================
# 5. HANDLERS.GO: Add all new handlers
#    - VersionDiff (with null for missing metrics)
#    - ServingHealthCheck
#    - ExperimentCorrelation
#    - PipelineHistory (record + list)
#    - ModelVersionRollback
# ============================================================
content = open('internal/api/handlers.go').read()

# Add "math" to imports
if '"math"' not in content:
    content = content.replace(
        '\t"strings"\n\t"time"',
        '\t"math"\n\t"strings"\n\t"time"'
    )

new_handlers = """
// --- Model Version Diff Handler ---

func (h *Handlers) VersionDiff(w http.ResponseWriter, r *http.Request) {
\tmodelName := r.PathValue("name")
\tv1Str := r.URL.Query().Get("v1")
\tv2Str := r.URL.Query().Get("v2")

\tif v1Str == "" || v2Str == "" {
\t\twriteError(w, http.StatusBadRequest, "v1 and v2 query parameters are required")
\t\treturn
\t}

\tv1Num, err := strconv.Atoi(v1Str)
\tif err != nil {
\t\twriteError(w, http.StatusBadRequest, "v1 must be a valid integer")
\t\treturn
\t}
\tv2Num, err := strconv.Atoi(v2Str)
\tif err != nil {
\t\twriteError(w, http.StatusBadRequest, "v2 must be a valid integer")
\t\treturn
\t}
\tif v1Num == v2Num {
\t\twriteError(w, http.StatusBadRequest, "v1 and v2 must be different")
\t\treturn
\t}

\tver1, err := h.Registry.GetVersion(modelName, v1Num)
\tif err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\tver2, err := h.Registry.GetVersion(modelName, v2Num)
\tif err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}

\t// Build metric diff — null for missing metrics
\tmetricDiff := make(map[string]interface{})
\tallMetrics := make(map[string]bool)
\tfor k := range ver1.Metrics {
\t\tallMetrics[k] = true
\t}
\tfor k := range ver2.Metrics {
\t\tallMetrics[k] = true
\t}
\tfor metric := range allMetrics {
\t\tv1Has := false
\t\tv2Has := false
\t\tvar v1Val, v2Val float64
\t\tif val, ok := ver1.Metrics[metric]; ok {
\t\t\tv1Val = val
\t\t\tv1Has = true
\t\t}
\t\tif val, ok := ver2.Metrics[metric]; ok {
\t\t\tv2Val = val
\t\t\tv2Has = true
\t\t}
\t\tentry := make(map[string]interface{})
\t\tif v1Has && v2Has {
\t\t\tentry["v1"] = v1Val
\t\t\tentry["v2"] = v2Val
\t\t\tentry["delta"] = v2Val - v1Val
\t\t} else if v1Has {
\t\t\tentry["v1"] = v1Val
\t\t\tentry["v2"] = nil
\t\t\tentry["delta"] = nil
\t\t} else {
\t\t\tentry["v1"] = nil
\t\t\tentry["v2"] = v2Val
\t\t\tentry["delta"] = nil
\t\t}
\t\tmetricDiff[metric] = entry
\t}

\t// Build tags
\tv1Tags := ver1.Tags
\tif v1Tags == nil {
\t\tv1Tags = []string{}
\t}
\tv2Tags := ver2.Tags
\tif v2Tags == nil {
\t\tv2Tags = []string{}
\t}

\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"model":       modelName,
\t\t"v1":          v1Num,
\t\t"v2":          v2Num,
\t\t"metric_diff": metricDiff,
\t\t"stage_diff":  map[string]interface{}{"v1": string(ver1.Stage), "v2": string(ver2.Stage)},
\t\t"tags_diff":   map[string]interface{}{"v1": v1Tags, "v2": v2Tags},
\t})
}

// --- Serving Health Check Handler ---

func (h *Handlers) ServingHealthCheck(w http.ResponseWriter, r *http.Request) {
\tname := r.PathValue("name")
\tresult, err := h.Serving.HealthCheck(name)
\tif err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, result)
}

// --- Experiment Metric Correlation Handler ---

func (h *Handlers) ExperimentCorrelation(w http.ResponseWriter, r *http.Request) {
\texpName := r.PathValue("name")
\tmetricsStr := r.URL.Query().Get("metrics")
\tif metricsStr == "" {
\t\twriteError(w, http.StatusBadRequest, "metrics query parameter is required")
\t\treturn
\t}

\tparts := strings.Split(metricsStr, ",")
\tif len(parts) != 2 {
\t\twriteError(w, http.StatusBadRequest, "metrics must contain exactly two metric names separated by comma")
\t\treturn
\t}
\tmetricX := strings.TrimSpace(parts[0])
\tmetricY := strings.TrimSpace(parts[1])

\tr_val, count, err := h.Experiment.ComputeCorrelation(expName, metricX, metricY)
\tif err != nil {
\t\terrMsg := err.Error()
\t\tif strings.Contains(errMsg, "not found") {
\t\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\t\treturn
\t\t}
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}

\t// Round to 4 decimal places
\tr_rounded := math.Round(r_val*10000) / 10000

\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"experiment": expName,
\t\t"metric_x":   metricX,
\t\t"metric_y":   metricY,
\t\t"r":          r_rounded,
\t\t"count":      count,
\t})
}

// --- Pipeline Execution History ---

type pipelineHistoryRecord struct {
\tID           int     `json:"id"`
\tPipelineName string  `json:"pipeline_name"`
\tStatus       string  `json:"status"`
\tTotalTimeMs  float64 `json:"total_time_ms"`
\tStepCount    int     `json:"step_count"`
\tRecordedAt   string  `json:"recorded_at"`
}

var (
\tpipelineHistory   []pipelineHistoryRecord
\tpipelineHistoryMu sync.Mutex
)

func (h *Handlers) RecordPipelineHistory(w http.ResponseWriter, r *http.Request) {
\tvar req struct {
\t\tPipelineName string  `json:"pipeline_name"`
\t\tStatus       string  `json:"status"`
\t\tTotalTimeMs  float64 `json:"total_time_ms"`
\t\tStepCount    int     `json:"step_count"`
\t}
\tif err := json.NewDecoder(r.Body).Decode(&req); err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid request body: %v", err)
\t\treturn
\t}
\tif req.PipelineName == "" {
\t\twriteError(w, http.StatusBadRequest, "pipeline_name is required")
\t\treturn
\t}

\tpipelineHistoryMu.Lock()
\tnewID := len(pipelineHistory) + 1
\trec := pipelineHistoryRecord{
\t\tID:           newID,
\t\tPipelineName: req.PipelineName,
\t\tStatus:       req.Status,
\t\tTotalTimeMs:  req.TotalTimeMs,
\t\tStepCount:    req.StepCount,
\t\tRecordedAt:   time.Now().UTC().Format(time.RFC3339),
\t}
\tpipelineHistory = append(pipelineHistory, rec)
\tpipelineHistoryMu.Unlock()

\twriteJSON(w, http.StatusCreated, rec)
}

func (h *Handlers) ListPipelineHistory(w http.ResponseWriter, r *http.Request) {
\tlimitStr := r.URL.Query().Get("limit")
\tlimit := 10
\tif limitStr != "" {
\t\tl, err := strconv.Atoi(limitStr)
\t\tif err == nil && l > 0 {
\t\t\tlimit = l
\t\t}
\t}

\tpipelineHistoryMu.Lock()
\ttotal := len(pipelineHistory)
\tstart := total - limit
\tif start < 0 {
\t\tstart = 0
\t}
\t// Most recent first
\trecords := make([]pipelineHistoryRecord, 0, limit)
\tfor i := total - 1; i >= start; i-- {
\t\trecords = append(records, pipelineHistory[i])
\t}
\tpipelineHistoryMu.Unlock()

\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"records":  records,
\t\t"total":    total,
\t\t"returned": len(records),
\t})
}

// --- Model Version Rollback Handler ---

func (h *Handlers) RollbackVersion(w http.ResponseWriter, r *http.Request) {
\tmodelName := r.PathValue("name")
\tnumStr := r.PathValue("num")
\tnum, err := strconv.Atoi(numStr)
\tif err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid version number: %v", err)
\t\treturn
\t}

\tif err := h.Registry.RollbackVersion(modelName, num); err != nil {
\t\terrMsg := err.Error()
\t\tif strings.Contains(errMsg, "not found") {
\t\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\t\treturn
\t\t}
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}

\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"status":  "rolled_back",
\t\t"model":   modelName,
\t\t"version": num,
\t\t"stage":   "development",
\t})
}
"""

# Add "sync" import if not present
if '"sync"' not in content:
    content = content.replace(
        '\t"math"\n\t"strings"',
        '\t"math"\n\t"strings"\n\t"sync"'
    )
else:
    # sync might already be present; check
    pass

# Ensure sync import exists
if '"sync"' not in content:
    content = content.replace(
        '\t"strings"\n\t"time"',
        '\t"strings"\n\t"sync"\n\t"time"'
    )

content = content.replace('// --- Helpers ---', new_handlers + '\n// --- Helpers ---')
open('internal/api/handlers.go', 'w').write(content)
print("handlers.go updated")

# ============================================================
# 6. ROUTER.GO: Add new routes
# ============================================================
content = open('internal/api/router.go').read()

# Add version diff route after version compare
content = content.replace(
    '\tmux.HandleFunc("GET /api/v1/models/{name}/versions/compare", h.CompareVersions)',
    '\tmux.HandleFunc("GET /api/v1/models/{name}/versions/compare", h.CompareVersions)\n\tmux.HandleFunc("GET /api/v1/models/{name}/versions/diff", h.VersionDiff)'
)

# Add rollback route after promote route
content = content.replace(
    '\tmux.HandleFunc("POST /api/v1/models/{name}/versions/{num}/annotations", h.AddAnnotation)',
    '\tmux.HandleFunc("POST /api/v1/models/{name}/versions/{num}/rollback", h.RollbackVersion)\n\tmux.HandleFunc("POST /api/v1/models/{name}/versions/{num}/annotations", h.AddAnnotation)'
)

# Add serving health check route after serving stats reset
content = content.replace(
    '\tmux.HandleFunc("POST /api/v1/serving/stats/reset", h.ResetServingStats)',
    '\tmux.HandleFunc("POST /api/v1/serving/stats/reset", h.ResetServingStats)\n\tmux.HandleFunc("GET /api/v1/serving/models/{name}/health", h.ServingHealthCheck)'
)

# Add experiment correlation route after metric history
content = content.replace(
    '\tmux.HandleFunc("GET /api/v1/experiments/{name}/metrics/{metric}/history", h.MetricHistory)',
    '\tmux.HandleFunc("GET /api/v1/experiments/{name}/metrics/{metric}/history", h.MetricHistory)\n\tmux.HandleFunc("GET /api/v1/experiments/{name}/correlation", h.ExperimentCorrelation)'
)

# Add pipeline history routes before pipeline execute
content = content.replace(
    '\tmux.HandleFunc("POST /api/v1/pipelines/execute", h.ExecutePipeline)',
    '\tmux.HandleFunc("POST /api/v1/pipelines/history/record", h.RecordPipelineHistory)\n\tmux.HandleFunc("GET /api/v1/pipelines/history", h.ListPipelineHistory)\n\tmux.HandleFunc("POST /api/v1/pipelines/execute", h.ExecutePipeline)'
)

open('internal/api/router.go', 'w').write(content)
print("router.go updated")

print("All Round 6 modifications applied successfully.")
PYEOF

# -------------------------------------------------------
# Rebuild
# -------------------------------------------------------
go build -o gomlops .
echo "All Round 6 changes applied successfully."
