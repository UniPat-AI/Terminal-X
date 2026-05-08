#!/bin/bash
set -e
cd /app

# ===============================================================
# Round 3 Solution — Conflict + Extension Phase
#
# Applies on top of Round 1+2 state:
#   Conflicts:
#     - Normalize transform [-1, 1] range (was [0, 1])
#     - Production demotion to staging (was archived)
#     - Weighted mean uses Metrics (was Parameters)
#   Extensions:
#     - Pipeline step skip condition
#     - Experiment metric history endpoint
#     - Experiment run metric update endpoint
# ===============================================================

python3 << 'PYEOF'
import os

# ============================================================
# STEPS.GO: Normalize [-1, 1] range
# ============================================================
content = open('internal/pipeline/steps.go').read()

# Change zero-range from 0.5 to 0.0
content = content.replace(
    'if rangeVal == 0 {\n\t\t\t\tresult[i] = 0.5\n\t\t\t}',
    'if rangeVal == 0 {\n\t\t\t\tresult[i] = 0.0\n\t\t\t}'
)

# Change normalize formula from [0,1] to [-1,1]
content = content.replace(
    'result[i] = (val - minVal) / rangeVal',
    'result[i] = 2.0*(val-minVal)/rangeVal - 1.0'
)

open('internal/pipeline/steps.go', 'w').write(content)

# ============================================================
# REGISTRY.GO: Production demotion to staging
# ============================================================
content = open('internal/registry/registry.go').read()

# Change the auto-demotion of old production version from archived to staging
content = content.replace(
    'v.Stage = StageArchived',
    'v.Stage = StageStaging'
)

open('internal/registry/registry.go', 'w').write(content)

# ============================================================
# EXPERIMENT.GO: Weighted mean from Metrics + new methods
# ============================================================
content = open('internal/experiment/experiment.go').read()

# Change weighted_mean weight source from Parameters to Metrics
# Also move weight check before value/runID append so we can skip cleanly
content = content.replace(
    '\t\tvalues = append(values, v)\n\t\trunIDs = append(runIDs, run.ID)\n\t\tif weightParam != "" {\n\t\t\tweights = append(weights, run.Parameters[weightParam])\n\t\t}',
    '\t\tif weightParam != "" {\n\t\t\twVal, wOk := run.Metrics[weightParam]\n\t\t\tif !wOk {\n\t\t\t\tcontinue\n\t\t\t}\n\t\t\tweights = append(weights, wVal)\n\t\t}\n\t\tvalues = append(values, v)\n\t\trunIDs = append(runIDs, run.ID)'
)

# Add MetricHistory and UpdateRunMetrics methods before the percentile function
content = content.replace(
    'func (t *Tracker) DeleteRun(',
    '''func (t *Tracker) MetricHistory(experimentName, metricName string) ([]map[string]interface{}, error) {
\tt.mu.RLock()
\tdefer t.mu.RUnlock()

\texp, exists := t.experiments[experimentName]
\tif !exists {
\t\treturn nil, fmt.Errorf("experiment %q not found", experimentName)
\t}

\tvar history []map[string]interface{}
\tfor _, run := range exp.Runs {
\t\tif val, ok := run.Metrics[metricName]; ok {
\t\t\thistory = append(history, map[string]interface{}{
\t\t\t\t"run_id": run.ID,
\t\t\t\t"value":  val,
\t\t\t})
\t\t}
\t}
\tif len(history) == 0 {
\t\treturn nil, fmt.Errorf("no values found for metric %q", metricName)
\t}
\treturn history, nil
}

func (t *Tracker) UpdateRunMetrics(experimentName, runID string, metrics map[string]float64) (*Run, error) {
\tt.mu.Lock()
\tdefer t.mu.Unlock()

\texp, exists := t.experiments[experimentName]
\tif !exists {
\t\treturn nil, fmt.Errorf("experiment %q not found", experimentName)
\t}

\tfor _, run := range exp.Runs {
\t\tif run.ID == runID {
\t\t\tfor k, v := range metrics {
\t\t\t\trun.Metrics[k] = v
\t\t\t}
\t\t\tt.saveExperiment(exp)
\t\t\treturn run, nil
\t\t}
\t}
\treturn nil, fmt.Errorf("run %q not found in experiment %q", runID, experimentName)
}

func (t *Tracker) DeleteRun('''
)

open('internal/experiment/experiment.go', 'w').write(content)

# ============================================================
# ENGINE.GO: Pipeline step skip condition
# ============================================================
content = open('internal/pipeline/engine.go').read()

# Add skip condition check before executor call (after variable substitution)
content = content.replace(
    '''\t\toutput, err := executor(resolvedConfig, input)''',
    '''\t\t// Check skip condition
\t\tif skipCond, scOk := resolvedConfig["skip_condition"].(map[string]interface{}); scOk {
\t\t\tscVar, _ := skipCond["var"].(string)
\t\t\tscOp, _ := skipCond["op"].(string)
\t\t\tscThresh, _ := skipCond["threshold"].(float64)
\t\t\tif scVal, scExists := vars[scVar]; scExists {
\t\t\t\tscFloat, _ := scVal.(float64)
\t\t\t\tshouldSkip := false
\t\t\t\tswitch scOp {
\t\t\t\tcase "gt":
\t\t\t\t\tshouldSkip = scFloat > scThresh
\t\t\t\tcase "lt":
\t\t\t\t\tshouldSkip = scFloat < scThresh
\t\t\t\tcase "eq":
\t\t\t\t\tshouldSkip = scFloat == scThresh
\t\t\t\tcase "gte":
\t\t\t\t\tshouldSkip = scFloat >= scThresh
\t\t\t\tcase "lte":
\t\t\t\t\tshouldSkip = scFloat <= scThresh
\t\t\t\tcase "ne":
\t\t\t\t\tshouldSkip = scFloat != scThresh
\t\t\t\t}
\t\t\t\tif shouldSkip {
\t\t\t\t\tskipOutput := map[string]interface{}{"status": "skipped", "data": []interface{}{}}
\t\t\t\t\tsr := &StepResult{
\t\t\t\t\t\tStepName:   step.Name,
\t\t\t\t\t\tStepType:   step.Type,
\t\t\t\t\t\tStatus:     "skipped",
\t\t\t\t\t\tOutput:     skipOutput,
\t\t\t\t\t\tDurationMs: float64(time.Since(stepStart).Microseconds()) / 1000.0,
\t\t\t\t\t}
\t\t\t\t\tresult.Steps = append(result.Steps, sr)
\t\t\t\t\tstepOutputs[step.Name] = skipOutput
\t\t\t\t\tcontinue
\t\t\t\t}
\t\t\t}
\t\t}

\t\toutput, err := executor(resolvedConfig, input)'''
)

open('internal/pipeline/engine.go', 'w').write(content)

# ============================================================
# HANDLERS.GO: New handlers for metric history + run update
# ============================================================
content = open('internal/api/handlers.go').read()

# Add new handlers before the Helpers section
new_handlers = """
// --- Experiment Metric History Handler ---

func (h *Handlers) MetricHistory(w http.ResponseWriter, r *http.Request) {
\texpName := r.PathValue("name")
\tmetricName := r.PathValue("metric")

\t// Check experiment exists first for 404 vs 400 distinction
\tif _, err := h.Experiment.GetExperiment(expName); err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}

\thistory, err := h.Experiment.MetricHistory(expName, metricName)
\tif err != nil {
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"experiment": expName,
\t\t"metric":     metricName,
\t\t"history":    history,
\t\t"count":      len(history),
\t})
}

// --- Experiment Run Update Handler ---

func (h *Handlers) UpdateRunMetrics(w http.ResponseWriter, r *http.Request) {
\texpName := r.PathValue("name")
\trunID := r.PathValue("id")

\tvar req struct {
\t\tMetrics map[string]float64 `json:"metrics"`
\t}
\tif err := json.NewDecoder(r.Body).Decode(&req); err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid request body: %v", err)
\t\treturn
\t}

\trun, err := h.Experiment.UpdateRunMetrics(expName, runID, req.Metrics)
\tif err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, run)
}
"""

content = content.replace('// --- Helpers ---', new_handlers + '\n// --- Helpers ---')
open('internal/api/handlers.go', 'w').write(content)

# ============================================================
# ROUTER.GO: New routes for metric history + run update
# ============================================================
content = open('internal/api/router.go').read()

# Add metric history route after aggregate route
content = content.replace(
    '\tmux.HandleFunc("GET /api/v1/experiments/{name}/metrics/{metric}/aggregate", h.AggregateMetric)',
    '\tmux.HandleFunc("GET /api/v1/experiments/{name}/metrics/{metric}/aggregate", h.AggregateMetric)\n\tmux.HandleFunc("GET /api/v1/experiments/{name}/metrics/{metric}/history", h.MetricHistory)'
)

# Add run update route after run delete route
content = content.replace(
    '\tmux.HandleFunc("DELETE /api/v1/experiments/{name}/runs/{id}", h.DeleteRun)',
    '\tmux.HandleFunc("DELETE /api/v1/experiments/{name}/runs/{id}", h.DeleteRun)\n\tmux.HandleFunc("PUT /api/v1/experiments/{name}/runs/{id}", h.UpdateRunMetrics)'
)

open('internal/api/router.go', 'w').write(content)

print("All Round 3 base modifications applied successfully.")
PYEOF

# ============================================================
# Round 3 Extended Items — Additional conflicts + extensions
# ============================================================

python3 << 'PYEOF'

# ============================================================
# EXPERIMENT.GO: SearchRuns method
# ============================================================
content = open('internal/experiment/experiment.go').read()

# Append SearchRuns method at end of file
content += '''

func (t *Tracker) SearchRuns(experimentName string, filters []map[string]interface{}) ([]*Run, error) {
	t.mu.RLock()
	defer t.mu.RUnlock()

	exp, exists := t.experiments[experimentName]
	if !exists {
		return nil, fmt.Errorf("experiment %q not found", experimentName)
	}

	result := make([]*Run, 0)
	for _, run := range exp.Runs {
		match := true
		for _, f := range filters {
			metric, _ := f["metric"].(string)
			op, _ := f["op"].(string)
			value, _ := f["value"].(float64)

			metricVal, ok := run.Metrics[metric]
			if !ok {
				match = false
				break
			}
			switch op {
			case "gt":
				if metricVal <= value { match = false }
			case "lt":
				if metricVal >= value { match = false }
			case "gte":
				if metricVal < value { match = false }
			case "lte":
				if metricVal > value { match = false }
			case "eq":
				if metricVal != value { match = false }
			}
			if !match { break }
		}
		if match {
			result = append(result, run)
		}
	}
	return result, nil
}
'''

open('internal/experiment/experiment.go', 'w').write(content)

# ============================================================
# HANDLERS.GO: Template enrichment + GetModel stage_summary +
#              SearchRuns handler
# ============================================================
content = open('internal/api/handlers.go').read()

# --- 1. Modify ExecuteTemplate to return template_info ---
content = content.replace(
    '''\tresult, err := h.Pipeline.Execute(resolvedPipeline, req.Input)
\tif err != nil {
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, result)
}

// --- Batch Inference Handler ---''',
    '''\tresult, err := h.Pipeline.Execute(resolvedPipeline, req.Input)
\tif err != nil {
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}

\t// Build template_info
\tresolvedParams := make(map[string]interface{})
\tvar defaultsUsed []string
\tif tmpl.Parameters != nil {
\t\tfor _, pd := range tmpl.Parameters {
\t\t\tif req.Params != nil {
\t\t\t\tif val, provided := req.Params[pd.Name]; provided {
\t\t\t\t\tresolvedParams[pd.Name] = val
\t\t\t\t} else if pd.Default != nil {
\t\t\t\t\tresolvedParams[pd.Name] = pd.Default
\t\t\t\t\tdefaultsUsed = append(defaultsUsed, pd.Name)
\t\t\t\t}
\t\t\t} else if pd.Default != nil {
\t\t\t\tresolvedParams[pd.Name] = pd.Default
\t\t\t\tdefaultsUsed = append(defaultsUsed, pd.Name)
\t\t\t}
\t\t}
\t}
\tif defaultsUsed == nil {
\t\tdefaultsUsed = []string{}
\t}
\tsort.Strings(defaultsUsed)

\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"template_info": map[string]interface{}{
\t\t\t"template_name":   name,
\t\t\t"resolved_params": resolvedParams,
\t\t\t"defaults_used":   defaultsUsed,
\t\t},
\t\t"status":        result.Status,
\t\t"steps":         result.Steps,
\t\t"total_time_ms": result.TotalTimeMs,
\t})
}

// --- Batch Inference Handler ---'''
)

# --- 2. Modify GetModel to include stage_summary ---
content = content.replace(
    '''func (h *Handlers) GetModel(w http.ResponseWriter, r *http.Request) {
\tname := r.PathValue("name")
\tmodel, err := h.Registry.GetModel(name)
\tif err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, model)
}''',
    '''func (h *Handlers) GetModel(w http.ResponseWriter, r *http.Request) {
\tname := r.PathValue("name")
\tmodel, err := h.Registry.GetModel(name)
\tif err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\tstageSummary := map[string]int{
\t\t"development": 0, "staging": 0, "production": 0, "archived": 0,
\t}
\tfor _, v := range model.Versions {
\t\tstageSummary[string(v.Stage)]++
\t}
\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"name":          model.Name,
\t\t"framework":     model.Framework,
\t\t"description":   model.Description,
\t\t"tags":          model.Tags,
\t\t"versions":      model.Versions,
\t\t"created_at":    model.CreatedAt,
\t\t"updated_at":    model.UpdatedAt,
\t\t"stage_summary": stageSummary,
\t})
}'''
)

# --- 3. Add new handler functions ---
new_handlers = """
// --- Experiment Run Search Handler ---

func (h *Handlers) SearchRuns(w http.ResponseWriter, r *http.Request) {
\texpName := r.PathValue("name")

\tif _, err := h.Experiment.GetExperiment(expName); err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}

\tvar req struct {
\t\tFilters []map[string]interface{} `json:"filters"`
\t}
\tif err := json.NewDecoder(r.Body).Decode(&req); err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid request body: %v", err)
\t\treturn
\t}

\truns, err := h.Experiment.SearchRuns(expName, req.Filters)
\tif err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"runs":  runs,
\t\t"count": len(runs),
\t})
}
"""

content = content.replace('// --- Helpers ---', new_handlers + '\n// --- Helpers ---')
open('internal/api/handlers.go', 'w').write(content)

# ============================================================
# ROUTER.GO: New route for run search
# ============================================================
content = open('internal/api/router.go').read()

# Add run search route after run update route
content = content.replace(
    '\tmux.HandleFunc("PUT /api/v1/experiments/{name}/runs/{id}", h.UpdateRunMetrics)',
    '\tmux.HandleFunc("PUT /api/v1/experiments/{name}/runs/{id}", h.UpdateRunMetrics)\n\tmux.HandleFunc("POST /api/v1/experiments/{name}/runs/search", h.SearchRuns)'
)

open('internal/api/router.go', 'w').write(content)

print("All Round 3 extended modifications applied successfully.")
PYEOF

# -------------------------------------------------------
# Rebuild
# -------------------------------------------------------
go build -o gomlops .
echo "All Round 3 changes applied successfully."
