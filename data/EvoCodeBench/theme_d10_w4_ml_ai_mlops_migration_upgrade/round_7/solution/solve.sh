#!/bin/bash
set -e
cd /app

# ===============================================================
# Round 7 Solution — Extension + Correction (Final Polish)
#
# Applies on top of Round 1+2+3+4+5+6 state:
#   Extensions:
#     1. Experiment leaderboard endpoint
#     2. Serving model reload endpoint
#     3. Experiment summary statistics endpoint
#     4. Serving model warmup endpoint
#   Corrections:
#     5. Pipeline validate: self-dependency check
#     6. Leaderboard tie-breaking by run ID
#     7. Pipeline validate: duplicate step name error format (add quotes)
#     8. DeleteRun returns deleted run data instead of status message
# ===============================================================

python3 << 'PYEOF'
import os

# ============================================================
# 1. EXPERIMENT.GO: Add Leaderboard, Summary methods + fix DeleteRun return
# ============================================================
content = open('internal/experiment/experiment.go').read()

# Fix DeleteRun to return (*Run, error) instead of error
content = content.replace(
    'func (t *Tracker) DeleteRun(experimentName, runID string) error {',
    'func (t *Tracker) DeleteRun(experimentName, runID string) (*Run, error) {'
)
content = content.replace(
    '''\texp, exists := t.experiments[experimentName]
\tif !exists {
\t\treturn fmt.Errorf("experiment %q not found", experimentName)
\t}

\tfor i, run := range exp.Runs {
\t\tif run.ID == runID {
\t\t\texp.Runs = append(exp.Runs[:i], exp.Runs[i+1:]...)
\t\t\tt.saveExperiment(exp)
\t\t\treturn nil
\t\t}
\t}
\treturn fmt.Errorf("run %q not found in experiment %q", runID, experimentName)''',
    '''\texp, exists := t.experiments[experimentName]
\tif !exists {
\t\treturn nil, fmt.Errorf("experiment %q not found", experimentName)
\t}

\tfor i, run := range exp.Runs {
\t\tif run.ID == runID {
\t\t\texp.Runs = append(exp.Runs[:i], exp.Runs[i+1:]...)
\t\t\tt.saveExperiment(exp)
\t\t\treturn run, nil
\t\t}
\t}
\treturn nil, fmt.Errorf("run %q not found in experiment %q", runID, experimentName)'''
)

# Add Leaderboard and Summary methods before CloneExperiment
content = content.replace(
    'func (t *Tracker) CloneExperiment(',
    '''func (t *Tracker) Leaderboard(experimentName, metricName, order string, limit int) (map[string]interface{}, error) {
	t.mu.RLock()
	defer t.mu.RUnlock()

	exp, exists := t.experiments[experimentName]
	if !exists {
		return nil, fmt.Errorf("experiment %q not found", experimentName)
	}

	type entry struct {
		RunID      string
		Value      float64
		Parameters map[string]float64
		Metrics    map[string]float64
	}

	var entries []entry
	for _, run := range exp.Runs {
		if val, ok := run.Metrics[metricName]; ok {
			entries = append(entries, entry{
				RunID:      run.ID,
				Value:      val,
				Parameters: run.Parameters,
				Metrics:    run.Metrics,
			})
		}
	}

	totalRuns := len(entries)

	sort.Slice(entries, func(i, j int) bool {
		if entries[i].Value != entries[j].Value {
			if order == "asc" {
				return entries[i].Value < entries[j].Value
			}
			return entries[i].Value > entries[j].Value
		}
		return entries[i].RunID < entries[j].RunID
	})

	if limit > 0 && limit < len(entries) {
		entries = entries[:limit]
	}

	resultEntries := make([]map[string]interface{}, len(entries))
	for i, e := range entries {
		resultEntries[i] = map[string]interface{}{
			"rank":       i + 1,
			"run_id":     e.RunID,
			"value":      e.Value,
			"parameters": e.Parameters,
			"metrics":    e.Metrics,
		}
	}

	return map[string]interface{}{
		"experiment": experimentName,
		"metric":     metricName,
		"order":      order,
		"entries":    resultEntries,
		"total_runs": totalRuns,
	}, nil
}

func (t *Tracker) SummaryStatistics(experimentName, metricName string) (map[string]interface{}, error) {
	t.mu.RLock()
	defer t.mu.RUnlock()

	exp, exists := t.experiments[experimentName]
	if !exists {
		return nil, fmt.Errorf("experiment %q not found", experimentName)
	}

	var values []float64
	for _, run := range exp.Runs {
		if val, ok := run.Metrics[metricName]; ok {
			values = append(values, val)
		}
	}

	if len(values) == 0 {
		return nil, fmt.Errorf("no runs have metric %q", metricName)
	}

	sort.Float64s(values)

	sum := 0.0
	for _, v := range values {
		sum += v
	}
	mean := sum / float64(len(values))

	var median float64
	n := len(values)
	if n%2 == 1 {
		median = values[n/2]
	} else {
		median = (values[n/2-1] + values[n/2]) / 2.0
	}

	return map[string]interface{}{
		"experiment": experimentName,
		"metric":     metricName,
		"count":      len(values),
		"min":        values[0],
		"max":        values[n-1],
		"mean":       mean,
		"median":     median,
	}, nil
}

func (t *Tracker) CloneExperiment('''
)

open('internal/experiment/experiment.go', 'w').write(content)
print("experiment.go updated")

# ============================================================
# 2. SERVING.GO: Add Reload and Warmup methods
# ============================================================
content = open('internal/serving/serving.go').read()

content = content.replace(
    '// computePrediction evaluates a model against input data.',
    '''// Reload re-fetches a loaded model's version from the registry to update stage/config.
func (s *Server) Reload(modelName string) (map[string]interface{}, error) {
	s.mu.Lock()
	defer s.mu.Unlock()

	loaded, exists := s.loaded[modelName]
	if !exists {
		return nil, fmt.Errorf("model %q is not loaded for serving", modelName)
	}

	version, err := s.registry.GetVersion(modelName, loaded.VersionNum)
	if err != nil {
		return nil, fmt.Errorf("reload failed: %w", err)
	}

	loaded.Stage = version.Stage
	loaded.ModelConfig = version.ModelConfig

	return map[string]interface{}{
		"status":      "reloaded",
		"model_name":  modelName,
		"version_num": loaded.VersionNum,
		"stage":       string(loaded.Stage),
	}, nil
}

// Warmup runs a test inference to warm up the model.
func (s *Server) Warmup(modelName string) (map[string]interface{}, error) {
	s.mu.RLock()
	loaded, exists := s.loaded[modelName]
	s.mu.RUnlock()

	if !exists {
		return nil, fmt.Errorf("model %q is not loaded for serving", modelName)
	}

	start := time.Now()
	req := &InferenceRequest{
		ModelName: modelName,
		Input:     []float64{0.0},
	}
	_, err := s.Infer(req)
	latency := float64(time.Since(start).Microseconds()) / 1000.0

	if err != nil {
		return nil, fmt.Errorf("warmup inference failed: %w", err)
	}

	return map[string]interface{}{
		"status":      "warmed_up",
		"model_name":  modelName,
		"version_num": loaded.VersionNum,
		"latency_ms":  latency,
	}, nil
}

// computePrediction evaluates a model against input data.'''
)

open('internal/serving/serving.go', 'w').write(content)
print("serving.go updated")

# ============================================================
# 3. ENGINE.GO: Fix duplicate step name format + add self-dependency check
# ============================================================
content = open('internal/pipeline/engine.go').read()

# Fix duplicate step name error format: %s -> %q (adds quotes)
content = content.replace(
    'errors = append(errors, fmt.Sprintf("duplicate step name: %s", name))',
    'errors = append(errors, fmt.Sprintf("duplicate step name: %q", name))'
)

# Add self-dependency check before unknown step types check
content = content.replace(
    '\t// Check for unknown step types\n\tfor _, s := range p.Steps {\n\t\tif _, ok := e.stepExecutors[s.Type]; !ok {\n\t\t\terrors = append(errors, fmt.Sprintf("unknown step type: %s", string(s.Type)))\n\t\t}\n\t}',
    '\t// Check for self-dependency\n\tfor _, s := range p.Steps {\n\t\tfor _, dep := range s.Dependencies {\n\t\t\tif dep == s.Name {\n\t\t\t\terrors = append(errors, fmt.Sprintf("step %q depends on itself", s.Name))\n\t\t\t}\n\t\t}\n\t}\n\n\t// Check for unknown step types\n\tfor _, s := range p.Steps {\n\t\tif _, ok := e.stepExecutors[s.Type]; !ok {\n\t\t\terrors = append(errors, fmt.Sprintf("unknown step type: %s", string(s.Type)))\n\t\t}\n\t}'
)

open('internal/pipeline/engine.go', 'w').write(content)
print("engine.go updated")

# ============================================================
# 4. HANDLERS.GO: Add new handlers + fix DeleteRun handler
# ============================================================
content = open('internal/api/handlers.go').read()

# Fix DeleteRun handler to return run data
content = content.replace(
    '''func (h *Handlers) DeleteRun(w http.ResponseWriter, r *http.Request) {
\texpName := r.PathValue("name")
\trunID := r.PathValue("id")
\tif err := h.Experiment.DeleteRun(expName, runID); err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
}''',
    '''func (h *Handlers) DeleteRun(w http.ResponseWriter, r *http.Request) {
\texpName := r.PathValue("name")
\trunID := r.PathValue("id")
\trun, err := h.Experiment.DeleteRun(expName, runID)
\tif err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, run)
}'''
)

new_handlers = """
// --- Experiment Leaderboard Handler ---

func (h *Handlers) Leaderboard(w http.ResponseWriter, r *http.Request) {
\texpName := r.PathValue("name")
\tmetricName := r.URL.Query().Get("metric")
\torder := r.URL.Query().Get("order")
\tlimitStr := r.URL.Query().Get("limit")

\tif metricName == "" {
\t\twriteError(w, http.StatusBadRequest, "metric query parameter is required")
\t\treturn
\t}

\tif order == "" {
\t\torder = "desc"
\t}
\tif order != "asc" && order != "desc" {
\t\twriteError(w, http.StatusBadRequest, "order must be 'asc' or 'desc'")
\t\treturn
\t}

\tlimit := 10
\tif limitStr != "" {
\t\tl, err := strconv.Atoi(limitStr)
\t\tif err != nil || l <= 0 {
\t\t\twriteError(w, http.StatusBadRequest, "limit must be a positive integer")
\t\t\treturn
\t\t}
\t\tlimit = l
\t}

\tresult, err := h.Experiment.Leaderboard(expName, metricName, order, limit)
\tif err != nil {
\t\terrMsg := err.Error()
\t\tif strings.Contains(errMsg, "not found") {
\t\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\t\treturn
\t\t}
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, result)
}

// --- Experiment Summary Handler ---

func (h *Handlers) ExperimentSummary(w http.ResponseWriter, r *http.Request) {
\texpName := r.PathValue("name")
\tmetricName := r.URL.Query().Get("metric")

\tif metricName == "" {
\t\twriteError(w, http.StatusBadRequest, "metric query parameter is required")
\t\treturn
\t}

\tresult, err := h.Experiment.SummaryStatistics(expName, metricName)
\tif err != nil {
\t\terrMsg := err.Error()
\t\tif strings.Contains(errMsg, "not found") {
\t\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\t\treturn
\t\t}
\t\tif strings.Contains(errMsg, "no runs have metric") {
\t\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\t\treturn
\t\t}
\t\twriteError(w, http.StatusInternalServerError, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, result)
}

// --- Serving Reload Handler ---

func (h *Handlers) ReloadModel(w http.ResponseWriter, r *http.Request) {
\tname := r.PathValue("name")
\tresult, err := h.Serving.Reload(name)
\tif err != nil {
\t\terrMsg := err.Error()
\t\tif strings.Contains(errMsg, "not loaded") {
\t\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\t\treturn
\t\t}
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, result)
}

// --- Serving Warmup Handler ---

func (h *Handlers) WarmupModel(w http.ResponseWriter, r *http.Request) {
\tname := r.PathValue("name")
\tresult, err := h.Serving.Warmup(name)
\tif err != nil {
\t\terrMsg := err.Error()
\t\tif strings.Contains(errMsg, "not loaded") {
\t\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\t\treturn
\t\t}
\t\twriteError(w, http.StatusInternalServerError, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, result)
}
"""

content = content.replace('// --- Helpers ---', new_handlers + '\n// --- Helpers ---')
open('internal/api/handlers.go', 'w').write(content)
print("handlers.go updated")

# ============================================================
# 5. ROUTER.GO: Add new routes
# ============================================================
content = open('internal/api/router.go').read()

# Add leaderboard and summary routes after metric history
content = content.replace(
    '\tmux.HandleFunc("GET /api/v1/experiments/{name}/metrics/{metric}/history", h.MetricHistory)',
    '\tmux.HandleFunc("GET /api/v1/experiments/{name}/metrics/{metric}/history", h.MetricHistory)\n\tmux.HandleFunc("GET /api/v1/experiments/{name}/leaderboard", h.Leaderboard)\n\tmux.HandleFunc("GET /api/v1/experiments/{name}/summary", h.ExperimentSummary)'
)

# Add reload and warmup routes after health check
content = content.replace(
    '\tmux.HandleFunc("GET /api/v1/serving/models/{name}/health", h.ServingHealthCheck)',
    '\tmux.HandleFunc("GET /api/v1/serving/models/{name}/health", h.ServingHealthCheck)\n\tmux.HandleFunc("POST /api/v1/serving/models/{name}/reload", h.ReloadModel)\n\tmux.HandleFunc("POST /api/v1/serving/models/{name}/warmup", h.WarmupModel)'
)

open('internal/api/router.go', 'w').write(content)
print("router.go updated")

print("All Round 7 modifications applied successfully.")
PYEOF

# -------------------------------------------------------
# Rebuild
# -------------------------------------------------------
go build -o gomlops .
echo "All Round 7 changes applied successfully."
