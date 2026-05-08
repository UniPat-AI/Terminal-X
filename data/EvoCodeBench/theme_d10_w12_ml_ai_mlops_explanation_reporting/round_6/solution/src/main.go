package main

import (
	"encoding/json"
	"fmt"
	"math"
	"math/rand"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
)

// ─── Data Model ─────────────────────────────────────────────────────────────

type Manifest struct {
	Model       ModelInfo   `json:"model"`
	Evaluations []EvalEntry `json:"evaluations"`
}

type ModelInfo struct {
	Name     string `json:"name"`
	Version  string `json:"version"`
	TaskType string `json:"task_type"`
}

type EvalEntry struct {
	Split       string       `json:"split"`
	Dataset     string       `json:"dataset"`
	Predictions []Prediction `json:"predictions"`
}

type Prediction struct {
	ID            string             `json:"id"`
	Actual        interface{}        `json:"actual"`
	Predicted     interface{}        `json:"predicted"`
	Probabilities map[string]float64 `json:"probabilities"`
}

type RegressionConfig struct {
	Thresholds map[string]ThresholdDef `json:"thresholds"`
	Rules      RulesDef               `json:"rules"`
}

// ThresholdDef supports both v2 (min_absolute_delta/min_relative_delta) and v3 (max_delta/max_relative_delta) formats
type ThresholdDef struct {
	// v3 fields (new)
	MaxDelta         *float64 `json:"max_delta,omitempty"`
	MaxRelativeDelta *float64 `json:"max_relative_delta,omitempty"`
	// v2 fields (legacy)
	MinAbsoluteDelta *float64 `json:"min_absolute_delta,omitempty"`
	MinRelativeDelta *float64 `json:"min_relative_delta,omitempty"`
	Severity         string   `json:"severity"`
}

// resolvedThreshold holds the normalized v3-style threshold values
type resolvedThreshold struct {
	MaxDelta         float64
	MaxRelativeDelta float64
	Severity         string
}

func (t ThresholdDef) resolve() resolvedThreshold {
	rt := resolvedThreshold{Severity: t.Severity}
	// New fields take precedence
	if t.MaxDelta != nil {
		rt.MaxDelta = *t.MaxDelta
	} else if t.MinAbsoluteDelta != nil {
		rt.MaxDelta = -(*t.MinAbsoluteDelta)
	}
	if t.MaxRelativeDelta != nil {
		rt.MaxRelativeDelta = *t.MaxRelativeDelta
	} else if t.MinRelativeDelta != nil {
		rt.MaxRelativeDelta = -(*t.MinRelativeDelta)
	}
	return rt
}

type RulesDef struct {
	MaxCriticalRegressions int `json:"max_critical_regressions"`
	MaxWarningRegressions  int `json:"max_warning_regressions"`
}

// ─── Metric results ─────────────────────────────────────────────────────────

type CIResult struct {
	Lower float64 `json:"lower"`
	Upper float64 `json:"upper"`
}

type SplitResult struct {
	Dataset             string                    `json:"dataset"`
	Metrics             map[string]float64        `json:"metrics"`
	ConfusionMatrix     *ConfusionMatrixResult    `json:"confusion_matrix,omitempty"`
	PerClassMetrics     map[string]PerClassResult `json:"per_class_metrics,omitempty"`
	ConfidenceIntervals map[string]*CIResult      `json:"confidence_intervals,omitempty"`
}

type ConfusionMatrixResult struct {
	Classes []string `json:"classes"`
	Matrix  [][]int  `json:"matrix"`
}

type PerClassResult struct {
	Precision float64 `json:"precision"`
	Recall    float64 `json:"recall"`
	F1        float64 `json:"f1"`
	Support   int     `json:"support"`
}

// ─── Comparison results ─────────────────────────────────────────────────────

type DeltaEntry struct {
	Baseline      float64  `json:"baseline"`
	Candidate     float64  `json:"candidate"`
	AbsoluteDelta float64  `json:"absolute_delta"`
	RelativeDelta *float64 `json:"relative_delta"`
}

type RegressionEntry struct {
	Severity        string   `json:"severity"`
	Direction       string   `json:"direction"`
	RegressedSplits []string `json:"regressed_splits"`
	Verdict         string   `json:"verdict"`
}

type OverallResult struct {
	Verdict             string `json:"verdict"`
	CriticalRegressions int    `json:"critical_regressions"`
	MaxCritical         int    `json:"max_critical_regressions"`
	WarningRegressions  int    `json:"warning_regressions"`
	MaxWarning          int    `json:"max_warning_regressions"`
}

// ─── Metric Direction ──────────────────────────────────────────────────────

var lowerIsBetter = map[string]bool{
	"mse":      true,
	"rmse":     true,
	"mae":      true,
	"log_loss": true,
	"smape":    true,
}

func metricDirection(name string) string {
	if lowerIsBetter[name] {
		return "lower-is-better"
	}
	return "higher-is-better"
}

// ─── Main ───────────────────────────────────────────────────────────────────

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "Usage: mlreport <evaluate|compare> [options]")
		os.Exit(2)
	}
	cmd := os.Args[1]
	switch cmd {
	case "evaluate":
		if err := runEvaluate(os.Args[2:]); err != nil {
			fmt.Fprintln(os.Stderr, "Error:", err)
			os.Exit(2)
		}
	case "compare":
		code, err := runCompare(os.Args[2:])
		if err != nil {
			fmt.Fprintln(os.Stderr, "Error:", err)
			os.Exit(2)
		}
		os.Exit(code)
	case "summary":
		if err := runSummary(os.Args[2:]); err != nil {
			fmt.Fprintln(os.Stderr, "Error:", err)
			os.Exit(2)
		}
	default:
		fmt.Fprintf(os.Stderr, "Unknown command: %s\n", cmd)
		os.Exit(2)
	}
}

// ─── CLI Parsing ────────────────────────────────────────────────────────────

func parseArgs(args []string) map[string]string {
	m := make(map[string]string)
	for i := 0; i < len(args); i++ {
		if strings.HasPrefix(args[i], "--") && i+1 < len(args) {
			key := strings.TrimPrefix(args[i], "--")
			m[key] = args[i+1]
			i++
		}
	}
	return m
}

func runEvaluate(args []string) error {
	p := parseArgs(args)
	manifestPath, ok := p["manifest"]
	if !ok {
		return fmt.Errorf("--manifest is required")
	}
	outputDir, ok := p["output-dir"]
	if !ok {
		return fmt.Errorf("--output-dir is required")
	}
	format := "both"
	if v, ok := p["format"]; ok {
		format = v
	}

	bootstrapN := 0
	if v, ok := p["bootstrap"]; ok {
		n, err := strconv.Atoi(v)
		if err != nil {
			return fmt.Errorf("--bootstrap must be an integer: %w", err)
		}
		bootstrapN = n
	}

	confidence := 0.95
	if v, ok := p["confidence"]; ok {
		f, err := strconv.ParseFloat(v, 64)
		if err != nil {
			return fmt.Errorf("--confidence must be a number: %w", err)
		}
		confidence = f
	}

	seed := int64(42)
	if v, ok := p["seed"]; ok {
		s, err := strconv.ParseInt(v, 10, 64)
		if err != nil {
			return fmt.Errorf("--seed must be an integer: %w", err)
		}
		seed = s
	}

	// Parse --split filter
	var splitFilter map[string]bool
	if v, ok := p["split"]; ok {
		splitFilter = make(map[string]bool)
		for _, s := range strings.Split(v, ",") {
			s = strings.TrimSpace(s)
			if s != "" {
				splitFilter[s] = true
			}
		}
	}

	manifest, err := loadManifest(manifestPath)
	if err != nil {
		return err
	}
	if err := validateManifest(manifest); err != nil {
		return err
	}

	// Validate --split values exist in manifest
	if splitFilter != nil {
		availableSplits := make(map[string]bool)
		for _, eval := range manifest.Evaluations {
			availableSplits[eval.Split] = true
		}
		for s := range splitFilter {
			if !availableSplits[s] {
				return fmt.Errorf("split %q not found in manifest", s)
			}
		}
	}

	results := make(map[string]*SplitResult)
	splitOrder := make([]string, 0)
	for _, eval := range manifest.Evaluations {
		// Skip splits not in filter
		if splitFilter != nil && !splitFilter[eval.Split] {
			continue
		}
		sr, err := computeSplitMetrics(manifest.Model.TaskType, eval)
		if err != nil {
			return fmt.Errorf("split %q: %w", eval.Split, err)
		}
		results[eval.Split] = sr
		splitOrder = append(splitOrder, eval.Split)
	}

	// Bootstrap CI computation: single PRNG shared across all splits and metrics
	if bootstrapN > 0 {
		rng := rand.New(rand.NewSource(seed))
		for _, eval := range manifest.Evaluations {
			if splitFilter != nil && !splitFilter[eval.Split] {
				continue
			}
			sr := results[eval.Split]
			ci := computeBootstrapCI(manifest.Model.TaskType, eval.Predictions, bootstrapN, confidence, rng)
			sr.ConfidenceIntervals = ci
		}
	}

	os.MkdirAll(outputDir, 0755)

	if format == "md" || format == "both" {
		md := generateEvalMarkdown(manifest.Model, results, splitOrder, bootstrapN > 0)
		if err := os.WriteFile(filepath.Join(outputDir, "report.md"), []byte(md), 0644); err != nil {
			return err
		}
	}
	if format == "json" || format == "both" {
		j := generateEvalJSON(manifest.Model, results, bootstrapN > 0)
		if err := os.WriteFile(filepath.Join(outputDir, "report.json"), []byte(j), 0644); err != nil {
			return err
		}
	}
	return nil
}

func runCompare(args []string) (int, error) {
	p := parseArgs(args)
	baselinePath, ok := p["baseline"]
	if !ok {
		return 2, fmt.Errorf("--baseline is required")
	}
	candidatePath, ok := p["candidate"]
	if !ok {
		return 2, fmt.Errorf("--candidate is required")
	}
	configPath, ok := p["config"]
	if !ok {
		return 2, fmt.Errorf("--config is required")
	}
	outputDir, ok := p["output-dir"]
	if !ok {
		return 2, fmt.Errorf("--output-dir is required")
	}
	format := "both"
	if v, ok := p["format"]; ok {
		format = v
	}

	// Parse --exclude-metric flag
	excludeMetrics := make(map[string]bool)
	if v, ok := p["exclude-metric"]; ok {
		for _, m := range strings.Split(v, ",") {
			m = strings.TrimSpace(m)
			if m != "" {
				excludeMetrics[m] = true
			}
		}
	}

	// Parse --split filter for compare
	var compareSplitFilter map[string]bool
	if v, ok := p["split"]; ok {
		compareSplitFilter = make(map[string]bool)
		for _, s := range strings.Split(v, ",") {
			s = strings.TrimSpace(s)
			if s != "" {
				compareSplitFilter[s] = true
			}
		}
	}

	baseline, err := loadManifest(baselinePath)
	if err != nil {
		return 2, err
	}
	candidate, err := loadManifest(candidatePath)
	if err != nil {
		return 2, err
	}
	config, err := loadRegressionConfig(configPath)
	if err != nil {
		return 2, err
	}

	if err := validateManifest(baseline); err != nil {
		return 2, fmt.Errorf("baseline: %w", err)
	}
	if err := validateManifest(candidate); err != nil {
		return 2, fmt.Errorf("candidate: %w", err)
	}
	if baseline.Model.TaskType != candidate.Model.TaskType {
		return 2, fmt.Errorf("task_type mismatch: baseline=%s, candidate=%s", baseline.Model.TaskType, candidate.Model.TaskType)
	}

	bSplits := make(map[string]bool)
	for _, e := range baseline.Evaluations {
		bSplits[e.Split] = true
	}
	cSplits := make(map[string]bool)
	for _, e := range candidate.Evaluations {
		cSplits[e.Split] = true
	}

	if compareSplitFilter != nil {
		// When --split is specified, only validate that specified splits exist in both
		for s := range compareSplitFilter {
			if !bSplits[s] {
				return 2, fmt.Errorf("split %q not found in baseline", s)
			}
			if !cSplits[s] {
				return 2, fmt.Errorf("split %q not found in candidate", s)
			}
		}
	} else {
		// Without --split, all splits must match exactly
		for s := range bSplits {
			if !cSplits[s] {
				return 2, fmt.Errorf("split %q in baseline but not in candidate", s)
			}
		}
		for s := range cSplits {
			if !bSplits[s] {
				return 2, fmt.Errorf("split %q in candidate but not in baseline", s)
			}
		}
	}

	bResults := make(map[string]*SplitResult)
	cResults := make(map[string]*SplitResult)
	splitOrder := make([]string, 0)

	for _, eval := range baseline.Evaluations {
		if compareSplitFilter != nil && !compareSplitFilter[eval.Split] {
			continue
		}
		sr, err := computeSplitMetrics(baseline.Model.TaskType, eval)
		if err != nil {
			return 2, err
		}
		bResults[eval.Split] = sr
		splitOrder = append(splitOrder, eval.Split)
	}
	for _, eval := range candidate.Evaluations {
		if compareSplitFilter != nil && !compareSplitFilter[eval.Split] {
			continue
		}
		sr, err := computeSplitMetrics(candidate.Model.TaskType, eval)
		if err != nil {
			return 2, err
		}
		cResults[eval.Split] = sr
	}

	deltas := computeDeltas(bResults, cResults, splitOrder)

	// Filter excluded metrics from regression config
	filteredConfig := config
	if len(excludeMetrics) > 0 {
		filteredThresholds := make(map[string]ThresholdDef)
		for k, v := range config.Thresholds {
			if !excludeMetrics[k] {
				filteredThresholds[k] = v
			}
		}
		filteredConfig = &RegressionConfig{
			Thresholds: filteredThresholds,
			Rules:      config.Rules,
		}
	}
	regAnalysis, overall := evaluateRegression(deltas, filteredConfig, splitOrder)

	os.MkdirAll(outputDir, 0755)

	if format == "md" || format == "both" {
		md := generateCompareMarkdown(baseline.Model, candidate.Model, deltas, regAnalysis, overall, splitOrder)
		if err := os.WriteFile(filepath.Join(outputDir, "comparison.md"), []byte(md), 0644); err != nil {
			return 2, err
		}
	}
	if format == "json" || format == "both" {
		j := generateCompareJSON(baseline.Model, candidate.Model, deltas, regAnalysis, overall)
		if err := os.WriteFile(filepath.Join(outputDir, "comparison.json"), []byte(j), 0644); err != nil {
			return 2, err
		}
	}

	if overall.Verdict == "FAIL" {
		return 1, nil
	}
	return 0, nil
}

func runSummary(args []string) error {
	p := parseArgs(args)
	reportPath, ok := p["report"]
	if !ok {
		return fmt.Errorf("--report is required")
	}

	data, err := os.ReadFile(reportPath)
	if err != nil {
		return fmt.Errorf("cannot read report %s: %w", reportPath, err)
	}

	var report struct {
		Model  ModelInfo                     `json:"model"`
		Splits map[string]json.RawMessage    `json:"splits"`
	}
	if err := json.Unmarshal(data, &report); err != nil {
		return fmt.Errorf("cannot parse report %s: %w", reportPath, err)
	}

	if report.Model.Name == "" || report.Model.TaskType == "" {
		return fmt.Errorf("invalid report: missing model info")
	}

	// Parse metrics from each split
	type splitMetrics struct {
		Metrics map[string]float64 `json:"metrics"`
	}
	allMetrics := make(map[string][]float64)
	for _, raw := range report.Splits {
		var sm splitMetrics
		if err := json.Unmarshal(raw, &sm); err != nil {
			continue
		}
		for k, v := range sm.Metrics {
			allMetrics[k] = append(allMetrics[k], v)
		}
	}

	// Primary metrics per task type
	var primaryMetrics []string
	switch report.Model.TaskType {
	case "binary_classification":
		primaryMetrics = []string{"accuracy", "f1", "auc_roc"}
	case "multiclass_classification":
		primaryMetrics = []string{"accuracy", "f1_macro"}
	case "regression":
		primaryMetrics = []string{"rmse", "mae", "r_squared"}
	}

	splitCount := len(report.Splits)

	// Build metric strings
	metricParts := make([]string, 0, len(primaryMetrics))
	for _, m := range primaryMetrics {
		vals := allMetrics[m]
		if len(vals) == 0 {
			continue
		}
		avg := 0.0
		for _, v := range vals {
			avg += v
		}
		avg /= float64(len(vals))
		metricParts = append(metricParts, fmt.Sprintf("%s=%s", m, strconv.FormatFloat(roundN(avg, 4), 'f', 4, 64)))
	}

	line := fmt.Sprintf("%s v%s (%s) — %d split(s): %s",
		report.Model.Name, report.Model.Version, report.Model.TaskType,
		splitCount, strings.Join(metricParts, ", "))
	fmt.Println(line)
	return nil
}

// ─── Loading ────────────────────────────────────────────────────────────────

func loadManifest(path string) (*Manifest, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("cannot read manifest %s: %w", path, err)
	}
	var m Manifest
	if err := json.Unmarshal(data, &m); err != nil {
		return nil, fmt.Errorf("cannot parse manifest %s: %w", path, err)
	}
	return &m, nil
}

func loadRegressionConfig(path string) (*RegressionConfig, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("cannot read config %s: %w", path, err)
	}
	var c RegressionConfig
	if err := json.Unmarshal(data, &c); err != nil {
		return nil, fmt.Errorf("cannot parse config %s: %w", path, err)
	}
	return &c, nil
}

// ─── Validation ─────────────────────────────────────────────────────────────

func validateManifest(m *Manifest) error {
	validTypes := map[string]bool{
		"binary_classification":     true,
		"multiclass_classification": true,
		"regression":                true,
	}
	if !validTypes[m.Model.TaskType] {
		return fmt.Errorf("invalid task_type: %s", m.Model.TaskType)
	}
	if m.Model.Name == "" {
		return fmt.Errorf("model.name is required")
	}
	if m.Model.Version == "" {
		return fmt.Errorf("model.version is required")
	}
	if len(m.Evaluations) == 0 {
		return fmt.Errorf("at least one evaluation is required")
	}
	for _, eval := range m.Evaluations {
		if len(eval.Predictions) == 0 {
			return fmt.Errorf("split %q has no predictions", eval.Split)
		}
		ids := make(map[string]bool)
		for _, p := range eval.Predictions {
			if ids[p.ID] {
				return fmt.Errorf("split %q has duplicate id %q", eval.Split, p.ID)
			}
			ids[p.ID] = true
			if m.Model.TaskType == "regression" {
				if _, ok := toFloat(p.Actual); !ok {
					return fmt.Errorf("split %q id %q: actual must be numeric for regression", eval.Split, p.ID)
				}
				if _, ok := toFloat(p.Predicted); !ok {
					return fmt.Errorf("split %q id %q: predicted must be numeric for regression", eval.Split, p.ID)
				}
			} else {
				if _, ok := p.Actual.(string); !ok {
					return fmt.Errorf("split %q id %q: actual must be string for classification", eval.Split, p.ID)
				}
				if _, ok := p.Predicted.(string); !ok {
					return fmt.Errorf("split %q id %q: predicted must be string for classification", eval.Split, p.ID)
				}
				if p.Probabilities == nil || len(p.Probabilities) == 0 {
					return fmt.Errorf("split %q id %q: probabilities required for classification", eval.Split, p.ID)
				}
			}
		}
	}
	return nil
}

func toFloat(v interface{}) (float64, bool) {
	switch val := v.(type) {
	case float64:
		return val, true
	case json.Number:
		f, err := val.Float64()
		return f, err == nil
	case int:
		return float64(val), true
	case int64:
		return float64(val), true
	default:
		return 0, false
	}
}

// ─── Metrics computation ────────────────────────────────────────────────────

func computeSplitMetrics(taskType string, eval EvalEntry) (*SplitResult, error) {
	sr := &SplitResult{
		Dataset: eval.Dataset,
		Metrics: make(map[string]float64),
	}
	switch taskType {
	case "binary_classification":
		computeBinaryMetrics(sr, eval.Predictions)
	case "multiclass_classification":
		computeMulticlassMetrics(sr, eval.Predictions)
	case "regression":
		computeRegressionMetrics(sr, eval.Predictions)
	}
	return sr, nil
}

func getPositiveClass(predictions []Prediction) (string, string) {
	classes := make(map[string]bool)
	for _, p := range predictions {
		classes[p.Actual.(string)] = true
	}
	sorted := make([]string, 0, len(classes))
	for c := range classes {
		sorted = append(sorted, c)
	}
	sort.Slice(sorted, func(i, j int) bool {
		return strings.ToLower(sorted[i]) < strings.ToLower(sorted[j])
	})
	return sorted[len(sorted)-1], sorted[0]
}

func computeBinaryMetrics(sr *SplitResult, preds []Prediction) {
	posClass, negClass := getPositiveClass(preds)
	var tp, fp, fn, tn int
	for _, p := range preds {
		actual := p.Actual.(string)
		predicted := p.Predicted.(string)
		if actual == posClass && predicted == posClass {
			tp++
		} else if actual == negClass && predicted == posClass {
			fp++
		} else if actual == posClass && predicted == negClass {
			fn++
		} else {
			tn++
		}
	}

	sr.Metrics["accuracy"] = safeDiv(float64(tp+tn), float64(tp+tn+fp+fn))
	prec := safeDiv(float64(tp), float64(tp+fp))
	rec := safeDiv(float64(tp), float64(tp+fn))
	sr.Metrics["precision"] = prec
	sr.Metrics["recall"] = rec
	sr.Metrics["f1"] = safeDiv(2*prec*rec, prec+rec)
	sr.Metrics["auc_roc"] = computeAUCROC(preds, posClass)
	sr.Metrics["log_loss"] = computeLogLoss(preds, posClass)

	classes := []string{negClass, posClass}
	sort.Slice(classes, func(i, j int) bool {
		return strings.ToLower(classes[i]) < strings.ToLower(classes[j])
	})
	cm := &ConfusionMatrixResult{Classes: classes}
	cm.Matrix = make([][]int, len(classes))
	for i := range classes {
		cm.Matrix[i] = make([]int, len(classes))
	}
	classIdx := make(map[string]int)
	for i, c := range classes {
		classIdx[c] = i
	}
	for _, p := range preds {
		ai := classIdx[p.Actual.(string)]
		pi := classIdx[p.Predicted.(string)]
		cm.Matrix[ai][pi]++
	}
	sr.ConfusionMatrix = cm
}

func computeAUCROC(preds []Prediction, posClass string) float64 {
	totalPos := 0
	totalNeg := 0
	for _, p := range preds {
		if p.Actual.(string) == posClass {
			totalPos++
		} else {
			totalNeg++
		}
	}
	if totalPos == 0 || totalNeg == 0 {
		return 0.0
	}

	type scored struct {
		prob  float64
		isPos bool
	}
	items := make([]scored, len(preds))
	for i, p := range preds {
		items[i] = scored{
			prob:  p.Probabilities[posClass],
			isPos: p.Actual.(string) == posClass,
		}
	}
	sort.SliceStable(items, func(i, j int) bool {
		if items[i].prob != items[j].prob {
			return items[i].prob > items[j].prob
		}
		if items[i].isPos != items[j].isPos {
			return items[i].isPos
		}
		return false
	})

	auc := 0.0
	cumTP := 0
	cumFP := 0
	prevTPR := 0.0
	prevFPR := 0.0
	for _, item := range items {
		if item.isPos {
			cumTP++
		} else {
			cumFP++
		}
		tpr := float64(cumTP) / float64(totalPos)
		fpr := float64(cumFP) / float64(totalNeg)
		auc += (fpr - prevFPR) * (tpr + prevTPR) / 2
		prevTPR = tpr
		prevFPR = fpr
	}
	return auc
}

func computeLogLoss(preds []Prediction, posClass string) float64 {
	n := float64(len(preds))
	sum := 0.0
	for _, p := range preds {
		prob := p.Probabilities[posClass]
		prob = math.Max(1e-15, math.Min(1-1e-15, prob))
		y := 0.0
		if p.Actual.(string) == posClass {
			y = 1.0
		}
		sum += y*math.Log(prob) + (1-y)*math.Log(1-prob)
	}
	return -sum / n
}

func computeMulticlassMetrics(sr *SplitResult, preds []Prediction) {
	classSet := make(map[string]bool)
	for _, p := range preds {
		classSet[p.Actual.(string)] = true
	}
	classes := make([]string, 0, len(classSet))
	for c := range classSet {
		classes = append(classes, c)
	}
	sort.Slice(classes, func(i, j int) bool {
		return strings.ToLower(classes[i]) < strings.ToLower(classes[j])
	})

	totalCorrect := 0
	for _, p := range preds {
		if p.Actual.(string) == p.Predicted.(string) {
			totalCorrect++
		}
	}
	sr.Metrics["accuracy"] = safeDiv(float64(totalCorrect), float64(len(preds)))

	perClass := make(map[string]PerClassResult)
	sumTP := 0
	sumFP := 0
	sumFN := 0
	for _, c := range classes {
		var tp, fp, fn int
		support := 0
		for _, p := range preds {
			actual := p.Actual.(string)
			predicted := p.Predicted.(string)
			if actual == c {
				support++
				if predicted == c {
					tp++
				} else {
					fn++
				}
			} else if predicted == c {
				fp++
			}
		}
		prec := safeDiv(float64(tp), float64(tp+fp))
		rec := safeDiv(float64(tp), float64(tp+fn))
		f1 := safeDiv(2*prec*rec, prec+rec)
		perClass[c] = PerClassResult{
			Precision: prec,
			Recall:    rec,
			F1:        f1,
			Support:   support,
		}
		sumTP += tp
		sumFP += fp
		sumFN += fn
	}
	sr.PerClassMetrics = perClass

	precMicro := safeDiv(float64(sumTP), float64(sumTP+sumFP))
	recMicro := safeDiv(float64(sumTP), float64(sumTP+sumFN))
	sr.Metrics["precision_micro"] = precMicro
	sr.Metrics["recall_micro"] = recMicro
	sr.Metrics["f1_micro"] = safeDiv(2*precMicro*recMicro, precMicro+recMicro)

	var sumPrec, sumRec, sumF1 float64
	var sumWPrec, sumWRec, sumWF1 float64
	totalSupport := 0
	for _, c := range classes {
		pc := perClass[c]
		sumPrec += pc.Precision
		sumRec += pc.Recall
		sumF1 += pc.F1
		sumWPrec += pc.Precision * float64(pc.Support)
		sumWRec += pc.Recall * float64(pc.Support)
		sumWF1 += pc.F1 * float64(pc.Support)
		totalSupport += pc.Support
	}
	nc := float64(len(classes))
	sr.Metrics["precision_macro"] = sumPrec / nc
	sr.Metrics["recall_macro"] = sumRec / nc
	sr.Metrics["f1_macro"] = sumF1 / nc
	sr.Metrics["precision_weighted"] = safeDiv(sumWPrec, float64(totalSupport))
	sr.Metrics["recall_weighted"] = safeDiv(sumWRec, float64(totalSupport))
	sr.Metrics["f1_weighted"] = safeDiv(sumWF1, float64(totalSupport))

	cm := &ConfusionMatrixResult{Classes: classes}
	cm.Matrix = make([][]int, len(classes))
	for i := range classes {
		cm.Matrix[i] = make([]int, len(classes))
	}
	classIdx := make(map[string]int)
	for i, c := range classes {
		classIdx[c] = i
	}
	for _, p := range preds {
		ai := classIdx[p.Actual.(string)]
		pi := classIdx[p.Predicted.(string)]
		cm.Matrix[ai][pi]++
	}
	sr.ConfusionMatrix = cm
}

func computeRegressionMetrics(sr *SplitResult, preds []Prediction) {
	n := float64(len(preds))
	actuals := make([]float64, len(preds))
	predicteds := make([]float64, len(preds))
	for i, p := range preds {
		actuals[i], _ = toFloat(p.Actual)
		predicteds[i], _ = toFloat(p.Predicted)
	}

	meanActual := 0.0
	for _, a := range actuals {
		meanActual += a
	}
	meanActual /= n

	ssRes := 0.0
	ssTot := 0.0
	sumAE := 0.0
	sumSE := 0.0
	smapeSum := 0.0
	smapeCount := 0.0
	for i := range actuals {
		diff := actuals[i] - predicteds[i]
		sumSE += diff * diff
		sumAE += math.Abs(diff)
		ssRes += diff * diff
		ssTot += (actuals[i] - meanActual) * (actuals[i] - meanActual)
		denom := math.Abs(actuals[i]) + math.Abs(predicteds[i])
		if denom >= 1e-10 {
			smapeSum += 2.0 * math.Abs(diff) / denom
			smapeCount++
		}
	}

	mse := sumSE / n
	sr.Metrics["mse"] = mse
	sr.Metrics["rmse"] = math.Sqrt(mse)
	sr.Metrics["mae"] = sumAE / n
	if ssTot == 0 {
		sr.Metrics["r_squared"] = 0.0
	} else {
		sr.Metrics["r_squared"] = 1 - ssRes/ssTot
	}
	if smapeCount == 0 {
		sr.Metrics["smape"] = 0.0
	} else {
		sr.Metrics["smape"] = (smapeSum / smapeCount) * 100
	}
}

// ─── Bootstrap Confidence Intervals ─────────────────────────────────────────

func ciMetricOrder(taskType string) []string {
	switch taskType {
	case "binary_classification":
		return []string{"accuracy", "precision", "recall", "f1", "auc_roc"}
	case "multiclass_classification":
		return []string{"accuracy", "f1_macro", "f1_weighted"}
	case "regression":
		return []string{"mse", "rmse", "mae", "r_squared", "smape"}
	}
	return nil
}

func computeBootstrapCI(taskType string, preds []Prediction, nBootstrap int, confidence float64, rng *rand.Rand) map[string]*CIResult {
	ciMetrics := ciMetricOrder(taskType)
	if len(ciMetrics) == 0 {
		return nil
	}

	n := len(preds)
	bootValues := make(map[string][]float64)
	for _, m := range ciMetrics {
		bootValues[m] = make([]float64, nBootstrap)
	}

	for b := 0; b < nBootstrap; b++ {
		sample := make([]Prediction, n)
		for i := 0; i < n; i++ {
			sample[i] = preds[rng.Intn(n)]
		}

		sr := &SplitResult{Metrics: make(map[string]float64)}
		switch taskType {
		case "binary_classification":
			computeBinaryMetrics(sr, sample)
		case "multiclass_classification":
			computeMulticlassMetrics(sr, sample)
		case "regression":
			computeRegressionMetrics(sr, sample)
		}

		for _, m := range ciMetrics {
			bootValues[m][b] = sr.Metrics[m]
		}
	}

	result := make(map[string]*CIResult)
	for _, m := range ciMetrics {
		vals := bootValues[m]
		sort.Float64s(vals)
		lowerIdx := int(math.Floor((1.0 - confidence) / 2.0 * float64(nBootstrap)))
		upperIdx := int(math.Floor((1.0+confidence)/2.0*float64(nBootstrap))) - 1
		if lowerIdx < 0 {
			lowerIdx = 0
		}
		if lowerIdx >= nBootstrap {
			lowerIdx = nBootstrap - 1
		}
		if upperIdx < 0 {
			upperIdx = 0
		}
		if upperIdx >= nBootstrap {
			upperIdx = nBootstrap - 1
		}
		result[m] = &CIResult{
			Lower: vals[lowerIdx],
			Upper: vals[upperIdx],
		}
	}
	return result
}

// ─── Comparison ─────────────────────────────────────────────────────────────

func computeDeltas(bResults, cResults map[string]*SplitResult, splitOrder []string) map[string]map[string]*DeltaEntry {
	deltas := make(map[string]map[string]*DeltaEntry)
	for _, split := range splitOrder {
		bsr := bResults[split]
		csr := cResults[split]
		deltas[split] = make(map[string]*DeltaEntry)
		for metric, bVal := range bsr.Metrics {
			cVal := csr.Metrics[metric]
			d := &DeltaEntry{
				Baseline:      bVal,
				Candidate:     cVal,
				AbsoluteDelta: cVal - bVal,
			}
			if math.Abs(bVal) > 1e-10 {
				rd := (cVal - bVal) / math.Abs(bVal)
				d.RelativeDelta = &rd
			}
			deltas[split][metric] = d
		}
	}
	return deltas
}

func evaluateRegression(deltas map[string]map[string]*DeltaEntry, config *RegressionConfig, splitOrder []string) (map[string]*RegressionEntry, *OverallResult) {
	regAnalysis := make(map[string]*RegressionEntry)

	for metric, thresh := range config.Thresholds {
		rt := thresh.resolve()
		dir := metricDirection(metric)
		entry := &RegressionEntry{
			Severity:        rt.Severity,
			Direction:       dir,
			RegressedSplits: make([]string, 0),
			Verdict:         "PASS",
		}
		for _, split := range splitOrder {
			splitDeltas, ok := deltas[split]
			if !ok {
				continue
			}
			d, ok := splitDeltas[metric]
			if !ok {
				continue
			}

			// Compute regression_delta based on direction
			var regressionDelta float64
			if dir == "higher-is-better" {
				regressionDelta = d.Baseline - d.Candidate // positive means candidate is worse
			} else {
				regressionDelta = d.Candidate - d.Baseline // positive means candidate is worse
			}

			regressed := false
			if regressionDelta > rt.MaxDelta {
				regressed = true
			}
			if math.Abs(d.Baseline) > 1e-10 {
				relRegDelta := regressionDelta / math.Abs(d.Baseline)
				if relRegDelta > rt.MaxRelativeDelta {
					regressed = true
				}
			}
			if regressed {
				entry.RegressedSplits = append(entry.RegressedSplits, split)
			}
		}
		if len(entry.RegressedSplits) > 0 {
			entry.Verdict = "REGRESSED"
		}
		regAnalysis[metric] = entry
	}

	critCount := 0
	warnCount := 0
	for _, entry := range regAnalysis {
		if entry.Verdict == "REGRESSED" {
			switch entry.Severity {
			case "critical":
				critCount++
			case "warning":
				warnCount++
			}
		}
	}

	overall := &OverallResult{
		Verdict:             "PASS",
		CriticalRegressions: critCount,
		MaxCritical:         config.Rules.MaxCriticalRegressions,
		WarningRegressions:  warnCount,
		MaxWarning:          config.Rules.MaxWarningRegressions,
	}
	if critCount > config.Rules.MaxCriticalRegressions || warnCount > config.Rules.MaxWarningRegressions {
		overall.Verdict = "FAIL"
	}

	return regAnalysis, overall
}

// ─── Markdown generation ────────────────────────────────────────────────────

func metricOrder(taskType string) []string {
	switch taskType {
	case "binary_classification":
		return []string{"accuracy", "precision", "recall", "f1", "auc_roc", "log_loss"}
	case "multiclass_classification":
		return []string{"accuracy", "precision_micro", "recall_micro", "f1_micro",
			"precision_macro", "recall_macro", "f1_macro",
			"precision_weighted", "recall_weighted", "f1_weighted"}
	case "regression":
		return []string{"mse", "rmse", "mae", "r_squared", "smape"}
	}
	return nil
}

func fmtVal(v float64) string {
	return strconv.FormatFloat(roundN(v, 6), 'f', 6, 64)
}

func generateEvalMarkdown(model ModelInfo, results map[string]*SplitResult, splitOrder []string, hasCI bool) string {
	var sb strings.Builder
	sb.WriteString(fmt.Sprintf("# Evaluation Report: %s v%s\n\n", model.Name, model.Version))
	sb.WriteString(fmt.Sprintf("Task type: %s\n\n", model.TaskType))

	ciMetrics := make(map[string]bool)
	if hasCI {
		for _, m := range ciMetricOrder(model.TaskType) {
			ciMetrics[m] = true
		}
	}

	sb.WriteString("## Summary\n\n")
	order := metricOrder(model.TaskType)
	sb.WriteString("| Metric |")
	for _, s := range splitOrder {
		sb.WriteString(fmt.Sprintf(" %s |", s))
	}
	sb.WriteString("\n|--------|")
	for range splitOrder {
		sb.WriteString("--------|")
	}
	sb.WriteString("\n")
	for _, m := range order {
		sb.WriteString(fmt.Sprintf("| %s |", m))
		for _, s := range splitOrder {
			sr := results[s]
			v := fmtVal(sr.Metrics[m])
			if hasCI && ciMetrics[m] && sr.ConfidenceIntervals != nil {
				if ci, ok := sr.ConfidenceIntervals[m]; ok {
					v = fmt.Sprintf("%s [%s, %s]", v, fmtVal(ci.Lower), fmtVal(ci.Upper))
				}
			}
			sb.WriteString(fmt.Sprintf(" %s |", v))
		}
		sb.WriteString("\n")
	}
	sb.WriteString("\n")

	for _, split := range splitOrder {
		sr := results[split]
		sb.WriteString(fmt.Sprintf("## Split: %s\n\n", split))
		sb.WriteString("### Dataset\n\n")
		sb.WriteString(fmt.Sprintf("%s\n\n", sr.Dataset))
		sb.WriteString("### Metrics\n\n")
		sb.WriteString("| Metric | Value |\n")
		sb.WriteString("|--------|-------|\n")
		for _, m := range order {
			sb.WriteString(fmt.Sprintf("| %s | %s |\n", m, fmtVal(sr.Metrics[m])))
		}
		sb.WriteString("\n")

		if sr.ConfusionMatrix != nil {
			sb.WriteString("### Confusion Matrix\n\n")
			sb.WriteString("|  |")
			for _, c := range sr.ConfusionMatrix.Classes {
				sb.WriteString(fmt.Sprintf(" Predicted: %s |", c))
			}
			sb.WriteString("\n|--|")
			for range sr.ConfusionMatrix.Classes {
				sb.WriteString("-----|")
			}
			sb.WriteString("\n")
			for i, c := range sr.ConfusionMatrix.Classes {
				sb.WriteString(fmt.Sprintf("| Actual: %s |", c))
				for _, val := range sr.ConfusionMatrix.Matrix[i] {
					sb.WriteString(fmt.Sprintf(" %d |", val))
				}
				sb.WriteString("\n")
			}
			sb.WriteString("\n")
		}

		if sr.PerClassMetrics != nil && len(sr.PerClassMetrics) > 0 {
			sb.WriteString("### Per-Class Metrics\n\n")
			sb.WriteString("| Class | Precision | Recall | F1 | Support |\n")
			sb.WriteString("|-------|-----------|--------|----|--------|\n")
			classOrder := sr.ConfusionMatrix.Classes
			for _, c := range classOrder {
				pc := sr.PerClassMetrics[c]
				sb.WriteString(fmt.Sprintf("| %s | %s | %s | %s | %d |\n",
					c, fmtVal(pc.Precision), fmtVal(pc.Recall), fmtVal(pc.F1), pc.Support))
			}
			sb.WriteString("\n")
		}

		if hasCI && sr.ConfidenceIntervals != nil && len(sr.ConfidenceIntervals) > 0 {
			sb.WriteString("### Confidence Intervals\n\n")
			sb.WriteString("| Metric | Lower | Upper |\n")
			sb.WriteString("|--------|-------|-------|\n")
			ciOrder := ciMetricOrder(model.TaskType)
			for _, m := range ciOrder {
				if ci, ok := sr.ConfidenceIntervals[m]; ok {
					sb.WriteString(fmt.Sprintf("| %s | %s | %s |\n", m, fmtVal(ci.Lower), fmtVal(ci.Upper)))
				}
			}
			sb.WriteString("\n")
		}
	}
	return sb.String()
}

func generateEvalJSON(model ModelInfo, results map[string]*SplitResult, hasCI bool) string {
	output := map[string]interface{}{
		"model": map[string]interface{}{
			"name":      model.Name,
			"version":   model.Version,
			"task_type": model.TaskType,
		},
		"splits": make(map[string]interface{}),
	}

	splits := output["splits"].(map[string]interface{})
	for splitName, sr := range results {
		splitOut := map[string]interface{}{
			"dataset": sr.Dataset,
			"metrics": roundMetrics(sr.Metrics),
		}
		if sr.ConfusionMatrix != nil {
			splitOut["confusion_matrix"] = map[string]interface{}{
				"classes": sr.ConfusionMatrix.Classes,
				"matrix":  sr.ConfusionMatrix.Matrix,
			}
		}
		if sr.PerClassMetrics != nil && len(sr.PerClassMetrics) > 0 {
			pcMap := make(map[string]interface{})
			for k, v := range sr.PerClassMetrics {
				pcMap[k] = map[string]interface{}{
					"precision": roundN(v.Precision, 6),
					"recall":    roundN(v.Recall, 6),
					"f1":        roundN(v.F1, 6),
					"support":   v.Support,
				}
			}
			splitOut["per_class_metrics"] = pcMap
		}
		if hasCI && sr.ConfidenceIntervals != nil && len(sr.ConfidenceIntervals) > 0 {
			ciMap := make(map[string]interface{})
			for k, v := range sr.ConfidenceIntervals {
				ciMap[k] = map[string]interface{}{
					"lower": roundN(v.Lower, 6),
					"upper": roundN(v.Upper, 6),
				}
			}
			splitOut["confidence_intervals"] = ciMap
		}
		splits[splitName] = splitOut
	}

	data, _ := json.MarshalIndent(output, "", "  ")
	return string(data) + "\n"
}

func generateCompareMarkdown(bModel, cModel ModelInfo, deltas map[string]map[string]*DeltaEntry, regAnalysis map[string]*RegressionEntry, overall *OverallResult, splitOrder []string) string {
	var sb strings.Builder
	sb.WriteString("# Model Comparison Report\n\n")
	sb.WriteString(fmt.Sprintf("Baseline: %s v%s\n", bModel.Name, bModel.Version))
	sb.WriteString(fmt.Sprintf("Candidate: %s v%s\n", cModel.Name, cModel.Version))
	sb.WriteString(fmt.Sprintf("Task type: %s\n\n", bModel.TaskType))

	sb.WriteString("## Performance Delta\n\n")
	sb.WriteString("| Metric | Split | Baseline | Candidate | Delta | Relative Delta |\n")
	sb.WriteString("|--------|-------|----------|-----------|-------|----------------|\n")
	order := metricOrder(bModel.TaskType)
	for _, metric := range order {
		for _, split := range splitOrder {
			d, ok := deltas[split][metric]
			if !ok {
				continue
			}
			relStr := "N/A"
			if d.RelativeDelta != nil {
				relStr = fmt.Sprintf("%.2f%%", *d.RelativeDelta*100)
			}
			sb.WriteString(fmt.Sprintf("| %s | %s | %s | %s | %s | %s |\n",
				metric, split, fmtVal(d.Baseline), fmtVal(d.Candidate),
				fmtVal(d.AbsoluteDelta), relStr))
		}
	}
	sb.WriteString("\n")

	sb.WriteString("## Regression Analysis\n\n")
	sb.WriteString("| Metric | Severity | Direction | Regressed Splits | Verdict |\n")
	sb.WriteString("|--------|----------|-----------|------------------|---------|\n")
	regMetrics := make([]string, 0, len(regAnalysis))
	for m := range regAnalysis {
		regMetrics = append(regMetrics, m)
	}
	sort.Strings(regMetrics)
	for _, m := range regMetrics {
		entry := regAnalysis[m]
		splits := strings.Join(entry.RegressedSplits, ", ")
		if splits == "" {
			splits = "-"
		}
		sb.WriteString(fmt.Sprintf("| %s | %s | %s | %s | %s |\n",
			m, entry.Severity, entry.Direction, splits, entry.Verdict))
	}
	sb.WriteString("\n")

	sb.WriteString("## Overall Verdict\n\n")
	sb.WriteString(fmt.Sprintf("Result: %s\n", overall.Verdict))
	sb.WriteString(fmt.Sprintf("Critical regressions: %d / %d\n", overall.CriticalRegressions, overall.MaxCritical))
	sb.WriteString(fmt.Sprintf("Warning regressions: %d / %d\n", overall.WarningRegressions, overall.MaxWarning))

	return sb.String()
}

func generateCompareJSON(bModel, cModel ModelInfo, deltas map[string]map[string]*DeltaEntry, regAnalysis map[string]*RegressionEntry, overall *OverallResult) string {
	output := map[string]interface{}{
		"baseline":  map[string]interface{}{"name": bModel.Name, "version": bModel.Version},
		"candidate": map[string]interface{}{"name": cModel.Name, "version": cModel.Version},
		"task_type": bModel.TaskType,
	}

	deltasOut := make(map[string]interface{})
	for split, mmap := range deltas {
		splitOut := make(map[string]interface{})
		for metric, d := range mmap {
			entry := map[string]interface{}{
				"baseline":       roundN(d.Baseline, 6),
				"candidate":      roundN(d.Candidate, 6),
				"absolute_delta": roundN(d.AbsoluteDelta, 6),
			}
			if d.RelativeDelta != nil {
				entry["relative_delta"] = roundN(*d.RelativeDelta, 6)
			} else {
				entry["relative_delta"] = nil
			}
			splitOut[metric] = entry
		}
		deltasOut[split] = splitOut
	}
	output["deltas"] = deltasOut

	regOut := make(map[string]interface{})
	for metric, entry := range regAnalysis {
		regOut[metric] = map[string]interface{}{
			"severity":         entry.Severity,
			"direction":        entry.Direction,
			"regressed_splits": entry.RegressedSplits,
			"verdict":          entry.Verdict,
		}
	}
	output["regression_analysis"] = regOut

	output["overall"] = map[string]interface{}{
		"verdict":                  overall.Verdict,
		"critical_regressions":     overall.CriticalRegressions,
		"max_critical_regressions": overall.MaxCritical,
		"warning_regressions":      overall.WarningRegressions,
		"max_warning_regressions":  overall.MaxWarning,
	}

	data, _ := json.MarshalIndent(output, "", "  ")
	return string(data) + "\n"
}

// ─── Helpers ────────────────────────────────────────────────────────────────

func safeDiv(num, denom float64) float64 {
	if denom == 0 {
		return 0.0
	}
	return num / denom
}

func roundN(v float64, n int) float64 {
	pow := math.Pow(10, float64(n))
	return math.Round(v*pow) / pow
}

func roundMetrics(m map[string]float64) map[string]float64 {
	out := make(map[string]float64)
	for k, v := range m {
		out[k] = roundN(v, 6)
	}
	return out
}
