#!/bin/bash
set -e
cd /app

# -------------------------------------------------------
# Fix 1: Registry GetModel — sort versions descending
# The sort comparator uses < (ascending); should use > (descending).
# -------------------------------------------------------
sed -i 's/result\.Versions\[i\]\.Number < result\.Versions\[j\]\.Number/result.Versions[i].Number > result.Versions[j].Number/' \
  internal/registry/registry.go

# -------------------------------------------------------
# Fix 2: Pipeline Engine — merge dependency outputs
# Currently passes the most-recently-executed step's output
# to any step with dependencies. Must instead merge data
# arrays from all declared dependencies.
# -------------------------------------------------------
sed -i '/var lastOutput map\[string\]interface{}/d' internal/pipeline/engine.go
sed -i 's/input = lastOutput/input = mergeOutputs(stepOutputs, step.Dependencies)/' internal/pipeline/engine.go
sed -i '/lastOutput = output/d' internal/pipeline/engine.go

# -------------------------------------------------------
# Fix 3: Experiment metrics
#   a) Skip runs that do not contain the requested metric
#   b) weighted_mean must divide by sum of weights, not count
# -------------------------------------------------------
python3 << 'PYEOF'
content = open('internal/experiment/experiment.go').read()

# 3a – skip runs missing the metric
content = content.replace(
    '''\tvar values []float64
\tvar weights []float64
\tfor _, run := range exp.Runs {
\t\tvalues = append(values, run.Metrics[metricName])
\t\tif weightParam != "" {
\t\t\tweights = append(weights, run.Parameters[weightParam])
\t\t}
\t}''',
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
\t}'''
)

# 3b – weighted_mean denominator
content = content.replace(
    'return weightedSum / float64(len(values)), nil',
    '''weightSum := 0.0
\t\tfor _, w := range weights {
\t\t\tweightSum += w
\t\t}
\t\tif weightSum == 0 {
\t\t\treturn 0, fmt.Errorf("weighted_mean: total weight is zero")
\t\t}
\t\treturn weightedSum / weightSum, nil'''
)

open('internal/experiment/experiment.go', 'w').write(content)
PYEOF

# -------------------------------------------------------
# Fix 4: Serving Infer — return version number, not stage
# -------------------------------------------------------
sed -i 's/Version:     string(loaded\.Stage),/Version:     loaded.VersionNum,/' \
  internal/serving/serving.go

# -------------------------------------------------------
# Fix 5: Pipeline normalize — divide by (max - min)
# -------------------------------------------------------
python3 << 'PYEOF'
content = open('internal/pipeline/steps.go').read()

content = content.replace(
    '''\t\tfor i, v := range data {
\t\t\tval, err := toFloat(v)
\t\t\tif err != nil {
\t\t\t\treturn nil, fmt.Errorf("transform normalize: element %d: %w", i, err)
\t\t\t}
\t\t\tif maxVal == 0 {
\t\t\t\tresult[i] = 0.0
\t\t\t} else {
\t\t\t\tresult[i] = (val - minVal) / maxVal
\t\t\t}
\t\t}''',
    '''\t\trangeVal := maxVal - minVal
\t\tfor i, v := range data {
\t\t\tval, err := toFloat(v)
\t\t\tif err != nil {
\t\t\t\treturn nil, fmt.Errorf("transform normalize: element %d: %w", i, err)
\t\t\t}
\t\t\tif rangeVal == 0 {
\t\t\t\tresult[i] = 0.0
\t\t\t} else {
\t\t\t\tresult[i] = (val - minVal) / rangeVal
\t\t\t}
\t\t}'''
)

open('internal/pipeline/steps.go', 'w').write(content)
PYEOF

# -------------------------------------------------------
# Fix 6: Pipeline filter — reversed comparisons
# The filter step has all comparisons backwards.
# -------------------------------------------------------
python3 << 'PYEOF'
content = open('internal/pipeline/steps.go').read()

content = content.replace(
    '''\t\tcase "gt":
\t\t\tkeep = val < threshold
\t\tcase "lt":
\t\t\tkeep = val > threshold
\t\tcase "gte":
\t\t\tkeep = val <= threshold
\t\tcase "lte":
\t\t\tkeep = val >= threshold
\t\tcase "eq":
\t\t\tkeep = val != threshold
\t\tcase "ne":
\t\t\tkeep = val == threshold''',
    '''\t\tcase "gt":
\t\t\tkeep = val > threshold
\t\tcase "lt":
\t\t\tkeep = val < threshold
\t\tcase "gte":
\t\t\tkeep = val >= threshold
\t\tcase "lte":
\t\t\tkeep = val <= threshold
\t\tcase "eq":
\t\t\tkeep = val == threshold
\t\tcase "ne":
\t\t\tkeep = val != threshold'''
)

open('internal/pipeline/steps.go', 'w').write(content)
PYEOF

# -------------------------------------------------------
# Fix 7: Model deletion must cascade to serving
# Currently DeleteModel only removes from registry,
# doesn't unload from serving cache.
# -------------------------------------------------------
python3 << 'PYEOF'
content = open('internal/api/handlers.go').read()

old_handler = '''func (h *Handlers) DeleteModel(w http.ResponseWriter, r *http.Request) {
\tname := r.PathValue("name")
\tif err := h.Registry.DeleteModel(name); err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\twriteJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
}'''

new_handler = '''func (h *Handlers) DeleteModel(w http.ResponseWriter, r *http.Request) {
\tname := r.PathValue("name")
\tif err := h.Registry.DeleteModel(name); err != nil {
\t\twriteError(w, http.StatusNotFound, "%v", err)
\t\treturn
\t}
\th.Serving.UnloadModel(name)
\twriteJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
}'''

content = content.replace(old_handler, new_handler)
open('internal/api/handlers.go', 'w').write(content)
PYEOF

# -------------------------------------------------------
# Fix 8: Aggregate count should reflect filtered runs
# Currently uses total runs instead of runs with metric.
# Need to return the count from AggregateMetric.
# -------------------------------------------------------
python3 << 'PYEOF'
content = open('internal/experiment/experiment.go').read()

# Change AggregateMetric to return (float64, int, error)
content = content.replace(
    'func (t *Tracker) AggregateMetric(experimentName, metricName, aggType, weightParam string) (float64, error) {',
    'func (t *Tracker) AggregateMetric(experimentName, metricName, aggType, weightParam string) (float64, int, error) {'
)

# Update error returns to include 0 count
content = content.replace(
    '\treturn 0, fmt.Errorf("experiment %q not found", experimentName)',
    '\treturn 0, 0, fmt.Errorf("experiment %q not found", experimentName)'
)
content = content.replace(
    '\treturn 0, fmt.Errorf("experiment %q has no runs", experimentName)',
    '\treturn 0, 0, fmt.Errorf("experiment %q has no runs", experimentName)'
)
content = content.replace(
    '\treturn 0, fmt.Errorf("no values found for metric %q", metricName)',
    '\treturn 0, 0, fmt.Errorf("no values found for metric %q", metricName)'
)
content = content.replace(
    '\treturn 0, fmt.Errorf("weighted_mean requires weight parameter")',
    '\treturn 0, 0, fmt.Errorf("weighted_mean requires weight parameter")'
)
content = content.replace(
    '\treturn 0, fmt.Errorf("weighted_mean: total weight is zero")',
    '\treturn 0, 0, fmt.Errorf("weighted_mean: total weight is zero")'
)
content = content.replace(
    '\treturn 0, fmt.Errorf("unknown aggregation type %q", aggType)',
    '\treturn 0, 0, fmt.Errorf("unknown aggregation type %q", aggType)'
)

# Update success returns to include count
content = content.replace(
    'return sum / float64(len(values)), nil',
    'return sum / float64(len(values)), len(values), nil'
)
content = content.replace(
    'return (sorted[n/2-1] + sorted[n/2]) / 2, nil',
    'return (sorted[n/2-1] + sorted[n/2]) / 2, len(values), nil'
)
content = content.replace(
    '\t\treturn sorted[n/2], nil',
    '\t\treturn sorted[n/2], len(values), nil'
)
content = content.replace(
    '\treturn percentile(sorted, 0.95), nil',
    '\treturn percentile(sorted, 0.95), len(values), nil'
)
content = content.replace(
    '\treturn percentile(sorted, 0.99), nil',
    '\treturn percentile(sorted, 0.99), len(values), nil'
)
content = content.replace(
    '\t\treturn weightedSum / weightSum, nil',
    '\t\treturn weightedSum / weightSum, len(values), nil'
)

open('internal/experiment/experiment.go', 'w').write(content)

# Fix the handler to use the count from AggregateMetric
content = open('internal/api/handlers.go').read()

content = content.replace(
    '''\tresult, err := h.Experiment.AggregateMetric(expName, metricName, aggType, weightParam)
\tif err != nil {
\t\twriteError(w, http.StatusBadRequest, "%v", err)
\t\treturn
\t}

\texp, _ := h.Experiment.GetExperiment(expName)
\trunCount := 0
\tif exp != nil {
\t\trunCount = len(exp.Runs)
\t}
\twriteJSON(w, http.StatusOK, map[string]interface{}{
\t\t"experiment": expName,
\t\t"metric":     metricName,
\t\t"type":       aggType,
\t\t"value":      result,
\t\t"count":      runCount,
\t})''',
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
\t})'''
)

open('internal/api/handlers.go', 'w').write(content)
PYEOF

# -------------------------------------------------------
# Fix 9: Experiment percentile — wrong interpolation index
# Uses p*n instead of p*(n-1) for rank calculation
# -------------------------------------------------------
sed -i 's/rank := p \* float64(n)/rank := p * float64(n-1)/' \
  internal/experiment/experiment.go

# -------------------------------------------------------
# Fix 10: Serving polynomial — xPow must start at 1.0
# Polynomial formula: sum(coefficients[i] * x^i)
# Bug starts xPow at x (computes x^(i+1) instead of x^i)
# -------------------------------------------------------
sed -i 's/xPow := x/xPow := 1.0/' \
  internal/serving/serving.go

# -------------------------------------------------------
# Rebuild
# -------------------------------------------------------
go build -o gomlops .
echo "All fixes applied successfully."
