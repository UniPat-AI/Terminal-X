#!/bin/bash
set -e
cd /app

# ===============================================================
# Round 2 Solution — Platform Enhancement Phase 1
#
# Applies on top of Round 1 fixed state:
#   - 3 new features: version comparison (mean/trend), pipeline
#     templates (PUT, name validation, sort, parameters),
#     batch inference (summary, stop_on_error)
#   - 2 corrections: normalize zero-range -> 0.5, aggregation run_ids
#   - 1 new pipeline aggregation: range
#   - Pipeline variable context + output transforms
#   - Tag-filtered experiment aggregation
#   - Template parameters with substitution
#   - Experiment run deletion
# ===============================================================

# -------------------------------------------------------
# 1. Create new file: pipeline template store (with parameters)
# -------------------------------------------------------
cat > internal/pipeline/templates.go << 'GOEOF'
package pipeline

import (
	"encoding/json"
	"fmt"
	"regexp"
	"sort"
	"strings"
	"sync"
	"time"
)

var validNameRe = regexp.MustCompile(`^[a-zA-Z0-9_-]+$`)

// Parameter defines a template parameter with name, type, and optional default.
type Parameter struct {
	Name    string      `json:"name"`
	Type    string      `json:"type"`
	Default interface{} `json:"default,omitempty"`
}

// Template represents a saved pipeline definition.
type Template struct {
	Name        string       `json:"name"`
	Description string       `json:"description"`
	Parameters  []*Parameter `json:"parameters"`
	Pipeline    *Pipeline    `json:"pipeline"`
	CreatedAt   time.Time    `json:"created_at"`
	UpdatedAt   *time.Time   `json:"updated_at"`
}

// TemplateStore manages pipeline templates in memory.
type TemplateStore struct {
	mu        sync.RWMutex
	templates map[string]*Template
}

// NewTemplateStore creates a new empty template store.
func NewTemplateStore() *TemplateStore {
	return &TemplateStore{
		templates: make(map[string]*Template),
	}
}

// ValidateName checks if a template name is valid.
func ValidateName(name string) error {
	if name == "" || len(name) > 64 || !validNameRe.MatchString(name) {
		return fmt.Errorf("invalid template name %q: must match [a-zA-Z0-9_-]+ and be 1-64 characters", name)
	}
	return nil
}

// Create adds a new template. Returns error if name already exists.
func (ts *TemplateStore) Create(name, description string, params []*Parameter, p *Pipeline) (*Template, error) {
	ts.mu.Lock()
	defer ts.mu.Unlock()
	if _, exists := ts.templates[name]; exists {
		return nil, fmt.Errorf("template %q already exists", name)
	}
	t := &Template{
		Name:        name,
		Description: description,
		Parameters:  params,
		Pipeline:    p,
		CreatedAt:   time.Now(),
		UpdatedAt:   nil,
	}
	ts.templates[name] = t
	return t, nil
}

// Get retrieves a template by name.
func (ts *TemplateStore) Get(name string) (*Template, error) {
	ts.mu.RLock()
	defer ts.mu.RUnlock()
	t, exists := ts.templates[name]
	if !exists {
		return nil, fmt.Errorf("template %q not found", name)
	}
	return t, nil
}

// Update modifies an existing template's description, parameters, and/or pipeline.
func (ts *TemplateStore) Update(name, description string, params []*Parameter, p *Pipeline) (*Template, error) {
	ts.mu.Lock()
	defer ts.mu.Unlock()
	t, exists := ts.templates[name]
	if !exists {
		return nil, fmt.Errorf("template %q not found", name)
	}
	t.Description = description
	t.Parameters = params
	t.Pipeline = p
	now := time.Now()
	t.UpdatedAt = &now
	return t, nil
}

// List returns all templates sorted by name or created_at.
func (ts *TemplateStore) List(sortBy string) []*Template {
	ts.mu.RLock()
	defer ts.mu.RUnlock()
	result := make([]*Template, 0, len(ts.templates))
	for _, t := range ts.templates {
		result = append(result, t)
	}
	if sortBy == "created_at" {
		sort.Slice(result, func(i, j int) bool {
			return result[i].CreatedAt.Before(result[j].CreatedAt)
		})
	} else {
		sort.Slice(result, func(i, j int) bool {
			return result[i].Name < result[j].Name
		})
	}
	return result
}

// Delete removes a template by name.
func (ts *TemplateStore) Delete(name string) error {
	ts.mu.Lock()
	defer ts.mu.Unlock()
	if _, exists := ts.templates[name]; !exists {
		return fmt.Errorf("template %q not found", name)
	}
	delete(ts.templates, name)
	return nil
}

// SubstituteParams replaces ${param.NAME} references in pipeline step configs.
func SubstituteParams(p *Pipeline, paramDefs []*Parameter, params map[string]interface{}) (*Pipeline, error) {
	paramVals := make(map[string]interface{})
	paramTypes := make(map[string]string)

	if paramDefs != nil {
		for _, pd := range paramDefs {
			paramTypes[pd.Name] = pd.Type
			if pd.Default != nil {
				paramVals[pd.Name] = pd.Default
			}
		}
	}

	// Check for unknown params
	for k := range params {
		if _, exists := paramTypes[k]; !exists {
			return nil, fmt.Errorf("unknown parameter %q", k)
		}
	}

	// Override with provided values
	for k, v := range params {
		paramVals[k] = v
	}

	// Check for missing required params
	if paramDefs != nil {
		for _, pd := range paramDefs {
			if _, exists := paramVals[pd.Name]; !exists {
				return nil, fmt.Errorf("missing required parameter %q", pd.Name)
			}
		}
	}

	if len(paramVals) == 0 {
		return p, nil
	}

	// Deep copy pipeline via JSON round-trip
	data, err := json.Marshal(p)
	if err != nil {
		return nil, err
	}
	var newPipeline Pipeline
	if err := json.Unmarshal(data, &newPipeline); err != nil {
		return nil, err
	}

	// Substitute in step configs
	prefix := "${param."
	suffix := "}"
	for _, step := range newPipeline.Steps {
		for k, v := range step.Config {
			if str, ok := v.(string); ok && strings.HasPrefix(str, prefix) && strings.HasSuffix(str, suffix) {
				paramName := str[len(prefix) : len(str)-len(suffix)]
				if val, exists := paramVals[paramName]; exists {
					step.Config[k] = val
				}
			}
		}
	}

	return &newPipeline, nil
}
GOEOF

# -------------------------------------------------------
# 2. Apply all code modifications via Python
# -------------------------------------------------------
python3 << 'PYEOF'
import os

# ============================================================
# ENGINE.GO: Add variable context, output transforms
# ============================================================
content = open('internal/pipeline/engine.go').read()

# Add sort import
content = content.replace(
    'import (\n\t"fmt"\n\t"time"\n)',
    'import (\n\t"fmt"\n\t"sort"\n\t"time"\n)'
)

# Expand Step struct with SetVars and OutputTransform
content = content.replace(
    '''type Step struct {
\tName         string                 `json:"name"`
\tType         StepType               `json:"type"`
\tConfig       map[string]interface{} `json:"config"`
\tDependencies []string               `json:"dependencies"`
}''',
    '''type Step struct {
\tName            string                 `json:"name"`
\tType            StepType               `json:"type"`
\tConfig          map[string]interface{} `json:"config"`
\tDependencies    []string               `json:"dependencies"`
\tSetVars         map[string]string      `json:"set_vars,omitempty"`
\tOutputTransform string                 `json:"output_transform,omitempty"`
}'''
)

# Add variable maps after stepOutputs initialization
content = content.replace(
    '''\tstepOutputs := make(map[string]map[string]interface{})

\tfor _, step := range ordered {''',
    '''\tstepOutputs := make(map[string]map[string]interface{})
\tvars := make(map[string]interface{})
\tvarSource := make(map[string]string)
\tancestors := computeAncestors(p.Steps)

\tfor _, step := range ordered {'''
)

# Add variable substitution before executor call
content = content.replace(
    '''\t\toutput, err := executor(step.Config, input)''',
    '''\t\t// Substitute variables in config
\t\tresolvedConfig, varErr := substituteVars(step.Config, vars, varSource, ancestors[step.Name])
\t\tif varErr != nil {
\t\t\tsr := &StepResult{
\t\t\t\tStepName:   step.Name,
\t\t\t\tStepType:   step.Type,
\t\t\t\tStatus:     "failed",
\t\t\t\tError:      varErr.Error(),
\t\t\t\tDurationMs: float64(time.Since(stepStart).Microseconds()) / 1000.0,
\t\t\t}
\t\t\tresult.Steps = append(result.Steps, sr)
\t\t\tresult.Status = "failed"
\t\t\tresult.TotalTimeMs = float64(time.Since(pipelineStart).Microseconds()) / 1000.0
\t\t\treturn result, nil
\t\t}

\t\toutput, err := executor(resolvedConfig, input)'''
)

# Add output transform and set_vars after successful execution
content = content.replace(
    '''\t\tsr.Status = "success"
\t\tsr.Output = output
\t\tresult.Steps = append(result.Steps, sr)

\t\tstepOutputs[step.Name] = output''',
    '''\t\t// Apply output transform
\t\toutput = applyOutputTransform(output, step.OutputTransform, resolvedConfig)

\t\t// Extract set_vars
\t\tif step.SetVars != nil {
\t\t\tfor varName, fieldPath := range step.SetVars {
\t\t\t\tfieldVal, fieldExists := output[fieldPath]
\t\t\t\tif !fieldExists {
\t\t\t\t\tsr := &StepResult{
\t\t\t\t\t\tStepName:   step.Name,
\t\t\t\t\t\tStepType:   step.Type,
\t\t\t\t\t\tStatus:     "failed",
\t\t\t\t\t\tError:      fmt.Sprintf("output field not found: %s", fieldPath),
\t\t\t\t\t\tDurationMs: duration,
\t\t\t\t\t}
\t\t\t\t\tresult.Steps = append(result.Steps, sr)
\t\t\t\t\tresult.Status = "failed"
\t\t\t\t\tresult.TotalTimeMs = float64(time.Since(pipelineStart).Microseconds()) / 1000.0
\t\t\t\t\treturn result, nil
\t\t\t\t}
\t\t\t\tfval, fok := toNumeric(fieldVal)
\t\t\t\tif !fok {
\t\t\t\t\tsr := &StepResult{
\t\t\t\t\t\tStepName:   step.Name,
\t\t\t\t\t\tStepType:   step.Type,
\t\t\t\t\t\tStatus:     "failed",
\t\t\t\t\t\tError:      fmt.Sprintf("non-numeric variable value for %s", varName),
\t\t\t\t\t\tDurationMs: duration,
\t\t\t\t\t}
\t\t\t\t\tresult.Steps = append(result.Steps, sr)
\t\t\t\t\tresult.Status = "failed"
\t\t\t\t\tresult.TotalTimeMs = float64(time.Since(pipelineStart).Microseconds()) / 1000.0
\t\t\t\t\treturn result, nil
\t\t\t\t}
\t\t\t\tvars[varName] = fval
\t\t\t\tvarSource[varName] = step.Name
\t\t\t}
\t\t}

\t\tsr.Status = "success"
\t\tsr.Output = output
\t\tresult.Steps = append(result.Steps, sr)

\t\tstepOutputs[step.Name] = output'''
)

# Append helper functions to engine.go
content += '''

// computeAncestors builds a set of all transitive dependencies for each step.
func computeAncestors(steps []*Step) map[string]map[string]bool {
\tdepMap := make(map[string][]string)
\tfor _, s := range steps {
\t\tdepMap[s.Name] = s.Dependencies
\t}
\tancestors := make(map[string]map[string]bool)
\tfor _, s := range steps {
\t\tanc := make(map[string]bool)
\t\tqueue := make([]string, len(s.Dependencies))
\t\tcopy(queue, s.Dependencies)
\t\tfor len(queue) > 0 {
\t\t\tdep := queue[0]
\t\t\tqueue = queue[1:]
\t\t\tif anc[dep] {
\t\t\t\tcontinue
\t\t\t}
\t\t\tanc[dep] = true
\t\t\tqueue = append(queue, depMap[dep]...)
\t\t}
\t\tancestors[s.Name] = anc
\t}
\treturn ancestors
}

// substituteVars replaces ${varname} references in step config with variable values.
func substituteVars(config map[string]interface{}, vars map[string]interface{}, varSource map[string]string, stepAncestors map[string]bool) (map[string]interface{}, error) {
\tresolved := make(map[string]interface{}, len(config))
\tfor k, v := range config {
\t\tstr, ok := v.(string)
\t\tif ok && len(str) > 3 && str[0] == \'$\' && str[1] == \'{\' && str[len(str)-1] == \'}\' {
\t\t\tvarName := str[2 : len(str)-1]
\t\t\tval, exists := vars[varName]
\t\t\tif !exists {
\t\t\t\treturn nil, fmt.Errorf("undefined variable %q", varName)
\t\t\t}
\t\t\tsrc, _ := varSource[varName]
\t\t\tif !stepAncestors[src] {
\t\t\t\treturn nil, fmt.Errorf("variable %q not in dependency chain", varName)
\t\t\t}
\t\t\tresolved[k] = val
\t\t} else {
\t\t\tresolved[k] = v
\t\t}
\t}
\treturn resolved, nil
}

// applyOutputTransform transforms the output data array of a step.
func applyOutputTransform(output map[string]interface{}, transform string, config map[string]interface{}) map[string]interface{} {
\tif transform == "" {
\t\treturn output
\t}
\tdata, ok := output["data"].([]interface{})
\tif !ok {
\t\treturn output
\t}

\tswitch transform {
\tcase "sort_asc":
\t\tfloats := make([]float64, 0, len(data))
\t\tfor _, v := range data {
\t\t\tf, err := toFloat(v)
\t\t\tif err == nil {
\t\t\t\tfloats = append(floats, f)
\t\t\t}
\t\t}
\t\tsort.Float64s(floats)
\t\tnewData := make([]interface{}, len(floats))
\t\tfor i, f := range floats {
\t\t\tnewData[i] = f
\t\t}
\t\toutput["data"] = newData

\tcase "sort_desc":
\t\tfloats := make([]float64, 0, len(data))
\t\tfor _, v := range data {
\t\t\tf, err := toFloat(v)
\t\t\tif err == nil {
\t\t\t\tfloats = append(floats, f)
\t\t\t}
\t\t}
\t\tsort.Sort(sort.Reverse(sort.Float64Slice(floats)))
\t\tnewData := make([]interface{}, len(floats))
\t\tfor i, f := range floats {
\t\t\tnewData[i] = f
\t\t}
\t\toutput["data"] = newData

\tcase "unique":
\t\tseen := make(map[float64]bool)
\t\tvar result []interface{}
\t\tfor _, v := range data {
\t\t\tf, err := toFloat(v)
\t\t\tif err == nil && !seen[f] {
\t\t\t\tseen[f] = true
\t\t\t\tresult = append(result, f)
\t\t\t}
\t\t}
\t\tif result == nil {
\t\t\tresult = []interface{}{}
\t\t}
\t\toutput["data"] = result

\tcase "reverse":
\t\tn := len(data)
\t\treversed := make([]interface{}, n)
\t\tfor i := range data {
\t\t\treversed[n-1-i] = data[i]
\t\t}
\t\toutput["data"] = reversed

\tcase "take":
\t\tcount := 0
\t\tif tc, ok := config["take_count"].(float64); ok {
\t\t\tcount = int(tc)
\t\t}
\t\tif count > len(data) {
\t\t\tcount = len(data)
\t\t}
\t\tif count > 0 {
\t\t\toutput["data"] = data[:count]
\t\t}
\t}
\treturn output
}

// toNumeric converts an interface value to float64.
func toNumeric(v interface{}) (float64, bool) {
\tswitch val := v.(type) {
\tcase float64:
\t\treturn val, true
\tcase int:
\t\treturn float64(val), true
\tcase int64:
\t\treturn float64(val), true
\tdefault:
\t\treturn 0, false
\t}
}
'''

open('internal/pipeline/engine.go', 'w').write(content)

# ============================================================
# STEPS.GO: Normalize zero-range -> 0.5, add range aggregation
# ============================================================
content = open('internal/pipeline/steps.go').read()

content = content.replace(
    'if rangeVal == 0 {\n\t\t\t\tresult[i] = 0.0\n\t\t\t}',
    'if rangeVal == 0 {\n\t\t\t\tresult[i] = 0.5\n\t\t\t}'
)

content = content.replace(
    '''\tcase "max":
\t\tresult = values[0]
\t\tfor _, v := range values[1:] {
\t\t\tif v > result {
\t\t\t\tresult = v
\t\t\t}
\t\t}
\tdefault:
\t\treturn nil, fmt.Errorf("aggregate: unknown operation %q", operation)''',
    '''\tcase "max":
\t\tresult = values[0]
\t\tfor _, v := range values[1:] {
\t\t\tif v > result {
\t\t\t\tresult = v
\t\t\t}
\t\t}
\tcase "range":
\t\tif len(values) < 2 {
\t\t\tresult = 0
\t\t} else {
\t\t\tminV := values[0]
\t\t\tmaxV := values[0]
\t\t\tfor _, v := range values[1:] {
\t\t\t\tif v < minV {
\t\t\t\t\tminV = v
\t\t\t\t}
\t\t\t\tif v > maxV {
\t\t\t\t\tmaxV = v
\t\t\t\t}
\t\t\t}
\t\t\tresult = maxV - minV
\t\t}
\tdefault:
\t\treturn nil, fmt.Errorf("aggregate: unknown operation %q", operation)'''
)

open('internal/pipeline/steps.go', 'w').write(content)

# ============================================================
# EXPERIMENT.GO: run_ids, tag filtering, DeleteRun
# ============================================================
content = open('internal/experiment/experiment.go').read()

# Change return type to include []string for run_ids and add tagFilters param
content = content.replace(
    'func (t *Tracker) AggregateMetric(experimentName, metricName, aggType, weightParam string) (float64, int, error) {',
    'func (t *Tracker) AggregateMetric(experimentName, metricName, aggType, weightParam string, tagFilters map[string]string) (float64, int, []string, error) {'
)

# Update error returns: add nil for runIDs
content = content.replace('return 0, 0, fmt.Errorf(', 'return 0, 0, nil, fmt.Errorf(')

# Update values loop to include tag filtering and runIDs collection
content = content.replace(
    '''\tvar values []float64
\tvar weights []float64
\tfor _, run := range exp.Runs {
\t\tv, ok := run.Metrics[metricName]
\t\tif !ok {
\t\t\tcontinue
\t\t}
\t\tvalues = append(values, v)
\t\tif weightParam != "" {
\t\t\tweights = append(weights, run.Parameters[weightParam])
\t\t}
\t}''',
    '''\tvar values []float64
\tvar weights []float64
\tvar runIDs []string
\tfor _, run := range exp.Runs {
\t\tif len(tagFilters) > 0 {
\t\t\tmatch := true
\t\t\tfor fk, fv := range tagFilters {
\t\t\t\tif run.Tags[fk] != fv {
\t\t\t\t\tmatch = false
\t\t\t\t\tbreak
\t\t\t\t}
\t\t\t}
\t\t\tif !match {
\t\t\t\tcontinue
\t\t\t}
\t\t}
\t\tv, ok := run.Metrics[metricName]
\t\tif !ok {
\t\t\tcontinue
\t\t}
\t\tvalues = append(values, v)
\t\trunIDs = append(runIDs, run.ID)
\t\tif weightParam != "" {
\t\t\tweights = append(weights, run.Parameters[weightParam])
\t\t}
\t}'''
)

# Update the "no values" error to check for tag filter case
content = content.replace(
    '''\tif len(values) == 0 {
\t\treturn 0, 0, nil, fmt.Errorf("no values found for metric %q", metricName)
\t}''',
    '''\tif len(values) == 0 {
\t\tif len(tagFilters) > 0 {
\t\t\treturn 0, 0, nil, fmt.Errorf("no runs match the specified tag filters for metric %q", metricName)
\t\t}
\t\treturn 0, 0, nil, fmt.Errorf("no values found for metric %q", metricName)
\t}'''
)

# Update all success returns to include runIDs
content = content.replace(', len(values), nil', ', len(values), runIDs, nil')

# Add DeleteRun method before the helper functions
content = content.replace(
    'func percentile(sorted []float64, p float64) float64 {',
    '''func (t *Tracker) DeleteRun(experimentName, runID string) error {
\tt.mu.Lock()
\tdefer t.mu.Unlock()

\texp, exists := t.experiments[experimentName]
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
\treturn fmt.Errorf("run %q not found in experiment %q", runID, experimentName)
}

func percentile(sorted []float64, p float64) float64 {'''
)

open('internal/experiment/experiment.go', 'w').write(content)

# ============================================================
# HANDLERS.GO: imports + all handler changes
# ============================================================
content = open('internal/api/handlers.go').read()

# Update imports
content = content.replace(
    'import (\n\t"encoding/json"\n\t"fmt"\n\t"net/http"\n\t"strconv"\n\n\t"gomlops/internal/pipeline"\n\t"gomlops/internal/registry"\n\t"gomlops/internal/serving"\n)',
    'import (\n\t"encoding/json"\n\t"fmt"\n\t"net/http"\n\t"sort"\n\t"strconv"\n\t"strings"\n\t"time"\n\n\t"gomlops/internal/pipeline"\n\t"gomlops/internal/registry"\n\t"gomlops/internal/serving"\n)'
)

# Update AggregateMetric handler to use tag_filter, run_ids, and new function signature
content = content.replace(
    '''\tresult, count, err := h.Experiment.AggregateMetric(expName, metricName, aggType, weightParam)
\tif err != nil {
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"experiment": expName,
\t\t"metric":     metricName,
\t\t"type":       aggType,
\t\t"value":      result,
\t\t"count":      count,
\t})''',
    '''\t// Parse tag filters
\ttagFilters := make(map[string]string)
\tfor _, tf := range r.URL.Query()["tag_filter"] {
\t\tparts := strings.SplitN(tf, ":", 2)
\t\tif len(parts) == 2 {
\t\t\ttagFilters[parts[0]] = parts[1]
\t\t}
\t}

\tresult, count, runIDs, err := h.Experiment.AggregateMetric(expName, metricName, aggType, weightParam, tagFilters)
\tif err != nil {
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"experiment": expName,
\t\t"metric":     metricName,
\t\t"type":       aggType,
\t\t"value":      result,
\t\t"count":      count,
\t\t"run_ids":    runIDs,
\t})'''
)

# Add new handler functions before the Helpers section
new_handlers = """
// --- Model Version Comparison ---

func (h *Handlers) CompareVersions(w http.ResponseWriter, r *http.Request) {
\tmodelName := r.PathValue("name")
\tversionsStr := r.URL.Query().Get("versions")
\tif versionsStr == "" {
\t\twriteError(w, http.StatusBadRequest, "versions query parameter is required")
\t\treturn
\t}

\tparts := strings.Split(versionsStr, ",")
\tif len(parts) < 2 {
\t\twriteError(w, http.StatusBadRequest, "at least 2 versions are required for comparison")
\t\treturn
\t}

\tvar versionNums []int
\tseen := make(map[int]bool)
\tfor _, p := range parts {
\t\tnum, err := strconv.Atoi(strings.TrimSpace(p))
\t\tif err != nil {
\t\t\twriteError(w, http.StatusBadRequest, "invalid version number: %s", p)
\t\t\treturn
\t\t}
\t\tif seen[num] {
\t\t\twriteError(w, http.StatusBadRequest, "duplicate version number: %d", num)
\t\t\treturn
\t\t}
\t\tseen[num] = true
\t\tversionNums = append(versionNums, num)
\t}
\tsort.Ints(versionNums)

\tif _, err := h.Registry.GetModel(modelName); err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}

\tvar versions []map[string]interface{}
\tfor _, num := range versionNums {
\t\tv, err := h.Registry.GetVersion(modelName, num)
\t\tif err != nil {
\t\t\twriteError(w, http.StatusBadRequest, "version %d not found", num)
\t\t\treturn
\t\t}
\t\tversions = append(versions, map[string]interface{}{
\t\t\t"number":  v.Number,
\t\t\t"stage":   v.Stage,
\t\t\t"metrics": v.Metrics,
\t\t})
\t}

\tallMetrics := make(map[string]bool)
\tfor _, v := range versions {
\t\tmetrics := v["metrics"].(map[string]float64)
\t\tfor k := range metrics {
\t\t\tallMetrics[k] = true
\t\t}
\t}

\tmetricSummary := make(map[string]interface{})
\tfor metric := range allMetrics {
\t\tvar vals []float64
\t\tvar firstVal, lastVal float64
\t\tfoundFirst := false
\t\tfor _, v := range versions {
\t\t\tmetrics := v["metrics"].(map[string]float64)
\t\t\tif val, ok := metrics[metric]; ok {
\t\t\t\tvals = append(vals, val)
\t\t\t\tif !foundFirst {
\t\t\t\t\tfirstVal = val
\t\t\t\t\tfoundFirst = true
\t\t\t\t}
\t\t\t\tlastVal = val
\t\t\t}
\t\t}
\t\tif len(vals) > 0 {
\t\t\tminVal := vals[0]
\t\t\tmaxVal := vals[0]
\t\t\tsum := 0.0
\t\t\tfor _, v := range vals {
\t\t\t\tif v < minVal {
\t\t\t\t\tminVal = v
\t\t\t\t}
\t\t\t\tif v > maxVal {
\t\t\t\t\tmaxVal = v
\t\t\t\t}
\t\t\t\tsum += v
\t\t\t}
\t\t\timprovement := lastVal - firstVal
\t\t\tvar trend string
\t\t\tif improvement > 0 {
\t\t\t\ttrend = "improving"
\t\t\t} else if improvement < 0 {
\t\t\t\ttrend = "degrading"
\t\t\t} else {
\t\t\t\ttrend = "stable"
\t\t\t}
\t\t\tmetricSummary[metric] = map[string]interface{}{
\t\t\t\t"min":         minVal,
\t\t\t\t"max":         maxVal,
\t\t\t\t"first":       firstVal,
\t\t\t\t"last":        lastVal,
\t\t\t\t"improvement": improvement,
\t\t\t\t"mean":        sum / float64(len(vals)),
\t\t\t\t"trend":       trend,
\t\t\t}
\t\t}
\t}

\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"model":          modelName,
\t\t"versions":       versions,
\t\t"metric_summary": metricSummary,
\t})
}

// --- Pipeline Template Handlers ---

func (h *Handlers) CreateTemplate(w http.ResponseWriter, r *http.Request) {
\tvar req struct {
\t\tName        string               `json:"name"`
\t\tDescription string               `json:"description"`
\t\tParameters  []*pipeline.Parameter `json:"parameters"`
\t\tPipeline    *pipeline.Pipeline   `json:"pipeline"`
\t}
\tif err := json.NewDecoder(r.Body).Decode(&req); err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid request body: %v", err)
\t\treturn
\t}
\tif err := pipeline.ValidateName(req.Name); err != nil {
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}
\ttmpl, err := h.Templates.Create(req.Name, req.Description, req.Parameters, req.Pipeline)
\tif err != nil {
\t\twriteError(w, http.StatusConflict, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusCreated, tmpl)
}

func (h *Handlers) ListTemplates(w http.ResponseWriter, r *http.Request) {
\tsortBy := r.URL.Query().Get("sort")
\ttemplates := h.Templates.List(sortBy)
\twriteJSON(w, http.StatusOK, templates)
}

func (h *Handlers) GetTemplate(w http.ResponseWriter, r *http.Request) {
\tname := r.PathValue("name")
\ttmpl, err := h.Templates.Get(name)
\tif err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, tmpl)
}

func (h *Handlers) UpdateTemplate(w http.ResponseWriter, r *http.Request) {
\tname := r.PathValue("name")
\tvar req struct {
\t\tDescription string               `json:"description"`
\t\tParameters  []*pipeline.Parameter `json:"parameters"`
\t\tPipeline    *pipeline.Pipeline   `json:"pipeline"`
\t}
\tif err := json.NewDecoder(r.Body).Decode(&req); err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid request body: %v", err)
\t\treturn
\t}
\ttmpl, err := h.Templates.Update(name, req.Description, req.Parameters, req.Pipeline)
\tif err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, tmpl)
}

func (h *Handlers) DeleteTemplate(w http.ResponseWriter, r *http.Request) {
\tname := r.PathValue("name")
\tif err := h.Templates.Delete(name); err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
}

func (h *Handlers) ExecuteTemplate(w http.ResponseWriter, r *http.Request) {
\tname := r.PathValue("name")
\ttmpl, err := h.Templates.Get(name)
\tif err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\tvar req struct {
\t\tInput  map[string]interface{} `json:"input"`
\t\tParams map[string]interface{} `json:"params"`
\t}
\tif err := json.NewDecoder(r.Body).Decode(&req); err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid request body: %v", err)
\t\treturn
\t}
\tif req.Input == nil {
\t\treq.Input = make(map[string]interface{})
\t}

\t// Handle parameter substitution
\tresolvedPipeline := tmpl.Pipeline
\tif tmpl.Parameters != nil && len(tmpl.Parameters) > 0 {
\t\tif req.Params == nil {
\t\t\treq.Params = make(map[string]interface{})
\t\t}
\t\trp, err := pipeline.SubstituteParams(tmpl.Pipeline, tmpl.Parameters, req.Params)
\t\tif err != nil {
\t\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\t\treturn
\t\t}
\t\tresolvedPipeline = rp
\t} else if req.Params != nil && len(req.Params) > 0 {
\t\twriteError(w, http.StatusBadRequest, "unknown parameter: template has no parameters")
\t\treturn
\t}

\tresult, err := h.Pipeline.Execute(resolvedPipeline, req.Input)
\tif err != nil {
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, result)
}

// --- Batch Inference Handler ---

func (h *Handlers) BatchInfer(w http.ResponseWriter, r *http.Request) {
\tvar req struct {
\t\tRequests []serving.InferenceRequest `json:"requests"`
\t\tStrategy string                     `json:"strategy"`
\t}
\tif err := json.NewDecoder(r.Body).Decode(&req); err != nil {
\t\twriteError(w, http.StatusBadRequest, "invalid request body: %v", err)
\t\treturn
\t}
\tif len(req.Requests) == 0 {
\t\twriteError(w, http.StatusBadRequest, "requests array is required and must not be empty")
\t\treturn
\t}
\tif req.Strategy == "" {
\t\treq.Strategy = "independent"
\t}

\tstart := time.Now()
\tresults := make([]interface{}, len(req.Requests))
\tsucceeded := 0
\tfailed := 0
\tskipped := 0
\terrorOccurred := false

\tfor i := range req.Requests {
\t\tif req.Strategy == "stop_on_error" && errorOccurred {
\t\t\tresults[i] = map[string]interface{}{
\t\t\t\t"model_name": req.Requests[i].ModelName,
\t\t\t\t"status":     "skipped",
\t\t\t}
\t\t\tskipped++
\t\t\tcontinue
\t\t}
\t\tresp, err := h.Serving.Infer(&req.Requests[i])
\t\tif err != nil {
\t\t\tresults[i] = map[string]interface{}{
\t\t\t\t"model_name": req.Requests[i].ModelName,
\t\t\t\t"error":      err.Error(),
\t\t\t}
\t\t\tfailed++
\t\t\terrorOccurred = true
\t\t} else {
\t\t\tresults[i] = resp
\t\t\tsucceeded++
\t\t}
\t}
\ttotalLatency := float64(time.Since(start).Microseconds()) / 1000.0

\tsummary := map[string]interface{}{
\t\t"total":     len(req.Requests),
\t\t"succeeded": succeeded,
\t\t"failed":    failed,
\t}
\tif req.Strategy == "stop_on_error" {
\t\tsummary["skipped"] = skipped
\t}

\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"results":          results,
\t\t"total_latency_ms": totalLatency,
\t\t"summary":          summary,
\t})
}

// --- Experiment Run Deletion Handler ---

func (h *Handlers) DeleteRun(w http.ResponseWriter, r *http.Request) {
\texpName := r.PathValue("name")
\trunID := r.PathValue("id")
\tif err := h.Experiment.DeleteRun(expName, runID); err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
}
"""

content = content.replace('// --- Helpers ---', new_handlers + '\n// --- Helpers ---')
open('internal/api/handlers.go', 'w').write(content)

# ============================================================
# ROUTER.GO: Handlers struct + NewRouter + new routes
# ============================================================
content = open('internal/api/router.go').read()

# Add Templates field to Handlers struct
content = content.replace(
    'type Handlers struct {\n\tRegistry   *registry.Registry\n\tPipeline   *pipeline.Engine\n\tExperiment *experiment.Tracker\n\tServing    *serving.Server\n}',
    'type Handlers struct {\n\tRegistry   *registry.Registry\n\tPipeline   *pipeline.Engine\n\tExperiment *experiment.Tracker\n\tServing    *serving.Server\n\tTemplates  *pipeline.TemplateStore\n}'
)

# Update NewRouter signature and initialization
content = content.replace(
    'func NewRouter(reg *registry.Registry, eng *pipeline.Engine, tracker *experiment.Tracker, srv *serving.Server) http.Handler {\n\th := &Handlers{\n\t\tRegistry:   reg,\n\t\tPipeline:   eng,\n\t\tExperiment: tracker,\n\t\tServing:    srv,\n\t}',
    'func NewRouter(reg *registry.Registry, eng *pipeline.Engine, tracker *experiment.Tracker, srv *serving.Server, ts *pipeline.TemplateStore) http.Handler {\n\th := &Handlers{\n\t\tRegistry:   reg,\n\t\tPipeline:   eng,\n\t\tExperiment: tracker,\n\t\tServing:    srv,\n\t\tTemplates:  ts,\n\t}'
)

# Add version comparison route
content = content.replace(
    '\tmux.HandleFunc("DELETE /api/v1/models/{name}", h.DeleteModel)',
    '\tmux.HandleFunc("GET /api/v1/models/{name}/versions/compare", h.CompareVersions)\n\tmux.HandleFunc("DELETE /api/v1/models/{name}", h.DeleteModel)'
)

# Add pipeline template routes
content = content.replace(
    '\t// Experiment endpoints',
    '\t// Pipeline template endpoints\n\tmux.HandleFunc("POST /api/v1/pipelines/templates", h.CreateTemplate)\n\tmux.HandleFunc("GET /api/v1/pipelines/templates", h.ListTemplates)\n\tmux.HandleFunc("GET /api/v1/pipelines/templates/{name}", h.GetTemplate)\n\tmux.HandleFunc("PUT /api/v1/pipelines/templates/{name}", h.UpdateTemplate)\n\tmux.HandleFunc("DELETE /api/v1/pipelines/templates/{name}", h.DeleteTemplate)\n\tmux.HandleFunc("POST /api/v1/pipelines/templates/{name}/execute", h.ExecuteTemplate)\n\n\t// Experiment endpoints'
)

# Add run delete route
content = content.replace(
    '\tmux.HandleFunc("GET /api/v1/experiments/{name}/metrics/{metric}/aggregate", h.AggregateMetric)',
    '\tmux.HandleFunc("GET /api/v1/experiments/{name}/metrics/{metric}/aggregate", h.AggregateMetric)\n\tmux.HandleFunc("DELETE /api/v1/experiments/{name}/runs/{id}", h.DeleteRun)'
)

# Add batch inference route
content = content.replace(
    '\tmux.HandleFunc("POST /api/v1/serving/infer", h.Infer)',
    '\tmux.HandleFunc("POST /api/v1/serving/infer", h.Infer)\n\tmux.HandleFunc("POST /api/v1/serving/batch", h.BatchInfer)'
)

open('internal/api/router.go', 'w').write(content)

# ============================================================
# MAIN.GO: create TemplateStore and pass to NewRouter
# ============================================================
content = open('main.go').read()
content = content.replace(
    '\trouter := api.NewRouter(reg, eng, tracker, srv)',
    '\tts := pipeline.NewTemplateStore()\n\trouter := api.NewRouter(reg, eng, tracker, srv, ts)'
)
open('main.go', 'w').write(content)

print("All Python modifications applied successfully.")
PYEOF

# -------------------------------------------------------
# 3. Rebuild
# -------------------------------------------------------
go build -o gomlops .
echo "All Round 2 changes applied successfully."
