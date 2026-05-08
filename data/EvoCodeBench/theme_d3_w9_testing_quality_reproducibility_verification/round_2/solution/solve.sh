#!/usr/bin/env bash
set -euo pipefail

cd /app

# Create new package directories
mkdir -p internal/policy internal/diff

###############################################################################
# Update internal/manifest/parser.go - Add Policy structs and validation
###############################################################################
cat > internal/manifest/parser.go << 'GOEOF'
package manifest

import (
	"encoding/json"
	"fmt"
	"os"
	"regexp"
)

var nameRe = regexp.MustCompile(`^[a-z][a-z0-9_-]{0,63}$`)

type Manifest struct {
	Name         string            `json:"name"`
	Version      string            `json:"version"`
	Verification Verification      `json:"verification"`
	Environment  Environment       `json:"environment"`
	Steps        []Step            `json:"steps"`
	References   map[string]string `json:"references,omitempty"`
	Policy       *Policy           `json:"policy,omitempty"`
}

type Verification struct {
	Passes    int    `json:"passes"`
	Algorithm string `json:"algorithm"`
	Mode      string `json:"mode"`
}

type Environment struct {
	Locale              string            `json:"locale"`
	Timezone            string            `json:"timezone"`
	Seed                *int              `json:"seed,omitempty"`
	EnvVars             map[string]string `json:"env_vars,omitempty"`
	BlockedEnvVars      []string          `json:"blocked_env_vars,omitempty"`
	NormalizePaths      bool              `json:"normalize_paths"`
	NormalizeTimestamps bool              `json:"normalize_timestamps"`
}

type Step struct {
	ID             string            `json:"id"`
	Command        string            `json:"command"`
	WorkingDir     string            `json:"working_dir,omitempty"`
	Inputs         []string          `json:"inputs,omitempty"`
	Outputs        []string          `json:"outputs,omitempty"`
	DependsOn      []string          `json:"depends_on,omitempty"`
	TimeoutSeconds int               `json:"timeout_seconds,omitempty"`
	EnvOverrides   map[string]string `json:"env_overrides,omitempty"`
}

type Policy struct {
	DefaultAction string       `json:"default_action,omitempty"`
	Rules         []PolicyRule `json:"rules"`
}

type PolicyRule struct {
	ID     string                 `json:"id"`
	Type   string                 `json:"type"`
	Params map[string]interface{} `json:"params"`
	Action string                 `json:"action"`
}

func Load(path string) (*Manifest, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		if os.IsNotExist(err) {
			return nil, fmt.Errorf("error: manifest not found: %s", path)
		}
		return nil, fmt.Errorf("error: reading manifest: %v", err)
	}
	var m Manifest
	if err := json.Unmarshal(data, &m); err != nil {
		return nil, fmt.Errorf("error: invalid manifest JSON: %v", err)
	}
	return &m, nil
}

func Validate(m *Manifest) error {
	if m.Name == "" {
		return fmt.Errorf("error: missing required field: name")
	}
	if !nameRe.MatchString(m.Name) {
		return fmt.Errorf("error: invalid name format: %q (must match ^[a-z][a-z0-9_-]{0,63}$)", m.Name)
	}
	if m.Version == "" {
		return fmt.Errorf("error: missing required field: version")
	}
	if m.Verification.Passes < 1 {
		return fmt.Errorf("error: passes must be >= 1, got %d", m.Verification.Passes)
	}
	if m.Verification.Algorithm != "sha256" && m.Verification.Algorithm != "blake2b" {
		return fmt.Errorf("error: invalid algorithm: %q (must be \"sha256\" or \"blake2b\")", m.Verification.Algorithm)
	}
	if m.Verification.Mode != "full" && m.Verification.Mode != "incremental" && m.Verification.Mode != "targeted" {
		return fmt.Errorf("error: invalid mode: %q (must be \"full\", \"incremental\", or \"targeted\")", m.Verification.Mode)
	}
	if len(m.Steps) == 0 {
		return fmt.Errorf("error: missing required field: steps")
	}

	// defaults
	if m.Environment.Locale == "" {
		m.Environment.Locale = "C"
	}
	if m.Environment.Timezone == "" {
		m.Environment.Timezone = "UTC"
	}

	ids := make(map[string]bool)
	for i := range m.Steps {
		s := &m.Steps[i]
		if s.ID == "" {
			return fmt.Errorf("error: missing required field: steps[%d].id", i)
		}
		if !nameRe.MatchString(s.ID) {
			return fmt.Errorf("error: invalid step id: %q (must match ^[a-z][a-z0-9_-]{0,63}$)", s.ID)
		}
		if ids[s.ID] {
			return fmt.Errorf("error: duplicate step id: %q", s.ID)
		}
		ids[s.ID] = true
		if s.Command == "" {
			return fmt.Errorf("error: missing required field: steps[%d].command", i)
		}
		if s.WorkingDir == "" {
			s.WorkingDir = "."
		}
		if s.TimeoutSeconds == 0 {
			s.TimeoutSeconds = 300
		}
	}

	for _, s := range m.Steps {
		for _, dep := range s.DependsOn {
			if !ids[dep] {
				return fmt.Errorf("error: unknown dependency: step %q depends on %q", s.ID, dep)
			}
		}
	}

	// Validate policy if present
	if m.Policy != nil {
		if err := ValidatePolicy(m.Policy, ids); err != nil {
			return err
		}
	}

	return nil
}

func ValidatePolicy(p *Policy, stepIDs map[string]bool) error {
	// Validate default_action
	if p.DefaultAction == "" {
		p.DefaultAction = "strict"
	}
	if p.DefaultAction != "strict" && p.DefaultAction != "lenient" {
		return fmt.Errorf("error: invalid default_action: %q (must be \"strict\" or \"lenient\")", p.DefaultAction)
	}

	ruleIDs := make(map[string]bool)
	validActions := map[string]bool{"allow": true, "warn": true, "require": true}
	validTypes := map[string]bool{"allow_variance": true, "min_consistency_rate": true, "required_steps": true, "ignore_steps": true}

	for _, rule := range p.Rules {
		// Check duplicate rule IDs
		if ruleIDs[rule.ID] {
			return fmt.Errorf("error: duplicate policy rule id: %q", rule.ID)
		}
		ruleIDs[rule.ID] = true

		// Validate rule type
		if !validTypes[rule.Type] {
			return fmt.Errorf("error: unknown policy rule type: %q", rule.Type)
		}

		// Validate action
		if !validActions[rule.Action] {
			return fmt.Errorf("error: invalid policy action: %q (must be \"allow\", \"warn\", or \"require\")", rule.Action)
		}

		// Validate type-specific params
		switch rule.Type {
		case "allow_variance":
			if _, ok := rule.Params["output_pattern"]; !ok {
				return fmt.Errorf("error: policy rule %q missing required param: \"output_pattern\"", rule.ID)
			}
		case "min_consistency_rate":
			rateVal, ok := rule.Params["rate"]
			if !ok {
				return fmt.Errorf("error: policy rule %q missing required param: \"rate\"", rule.ID)
			}
			rate, ok := toFloat64(rateVal)
			if !ok || rate < 0.0 || rate > 1.0 {
				return fmt.Errorf("error: invalid min_consistency_rate: rate must be between 0.0 and 1.0")
			}
			if _, ok := rule.Params["step_pattern"]; !ok {
				return fmt.Errorf("error: policy rule %q missing required param: \"step_pattern\"", rule.ID)
			}
		case "required_steps":
			stepsVal, ok := rule.Params["steps"]
			if !ok {
				return fmt.Errorf("error: policy rule %q missing required param: \"steps\"", rule.ID)
			}
			steps := toStringSlice(stepsVal)
			for _, s := range steps {
				if !stepIDs[s] {
					return fmt.Errorf("error: unknown step in policy rule %q: %q", rule.ID, s)
				}
			}
		case "ignore_steps":
			stepsVal, ok := rule.Params["steps"]
			if !ok {
				return fmt.Errorf("error: policy rule %q missing required param: \"steps\"", rule.ID)
			}
			steps := toStringSlice(stepsVal)
			for _, s := range steps {
				if !stepIDs[s] {
					return fmt.Errorf("error: unknown step in policy rule %q: %q", rule.ID, s)
				}
			}
		}
	}
	return nil
}

func toFloat64(v interface{}) (float64, bool) {
	switch val := v.(type) {
	case float64:
		return val, true
	case float32:
		return float64(val), true
	case int:
		return float64(val), true
	case int64:
		return float64(val), true
	case json.Number:
		f, err := val.Float64()
		return f, err == nil
	}
	return 0, false
}

func toStringSlice(v interface{}) []string {
	arr, ok := v.([]interface{})
	if !ok {
		return nil
	}
	result := make([]string, 0, len(arr))
	for _, item := range arr {
		if s, ok := item.(string); ok {
			result = append(result, s)
		}
	}
	return result
}
GOEOF

###############################################################################
# internal/policy/policy.go - Policy evaluation engine
###############################################################################
cat > internal/policy/policy.go << 'GOEOF'
package policy

import (
	"fmt"
	"path/filepath"
	"sort"

	"repro-verify/internal/manifest"
	"repro-verify/internal/report"
)

// PolicyEvaluation is the report section for policy results
type PolicyEvaluation struct {
	PolicyOverallStatus   string                    `json:"policy_overall_status"`
	DefaultAction         string                    `json:"default_action"`
	RulesEvaluated        []RuleEvalResult          `json:"rules_evaluated"`
	EffectiveStepStatuses map[string]string          `json:"effective_step_statuses"`
	Warnings              []string                   `json:"warnings"`
}

type RuleEvalResult struct {
	RuleID         string   `json:"rule_id"`
	RuleType       string   `json:"rule_type"`
	MatchedSteps   []string `json:"matched_steps"`
	MatchedOutputs []string `json:"matched_outputs"`
	Action         string   `json:"action"`
	Effect         string   `json:"effect"`
	Details        string   `json:"details"`
}

// Evaluate runs the policy engine on a completed report
func Evaluate(m *manifest.Manifest, rep *report.Report) *PolicyEvaluation {
	p := m.Policy
	eval := &PolicyEvaluation{
		DefaultAction:         p.DefaultAction,
		RulesEvaluated:        []RuleEvalResult{},
		EffectiveStepStatuses: make(map[string]string),
		Warnings:              []string{},
	}

	// Build maps from the report for easy access
	stepReports := make(map[string]*report.StepReport)
	for i := range rep.Steps {
		stepReports[rep.Steps[i].ID] = &rep.Steps[i]
	}

	// Track which outputs have already been matched by a rule (first match wins)
	// Key: "stepID:outputPath"
	matchedOutputs := make(map[string]bool)
	// Track which steps have been matched by step-level rules
	matchedSteps := make(map[string]bool)

	// Track effective output statuses: key = "stepID:outputPath", value = effective pass/fail
	// true = effectively PASS, false = effectively FAIL
	effectiveOutputStatus := make(map[string]bool)

	// Initialize effective output statuses from raw report
	for _, sr := range rep.Steps {
		for _, out := range sr.Outputs {
			key := sr.ID + ":" + out.Path
			outputFail := false
			if !out.CrossPassConsistent {
				outputFail = true
			}
			if out.ReferenceMatch != nil && !*out.ReferenceMatch {
				outputFail = true
			}
			effectiveOutputStatus[key] = !outputFail
		}
	}

	// Track ignored steps
	ignoredSteps := make(map[string]bool)

	// Track required steps (from required_steps rules)
	requiredStepsMap := make(map[string]bool) // steps required by "require" action
	allowedNonRequired := make(map[string]bool) // steps allowed to fail by "allow" action on required_steps

	// Process each rule in order
	for _, rule := range p.Rules {
		ruleResult := RuleEvalResult{
			RuleID:         rule.ID,
			RuleType:       rule.Type,
			MatchedSteps:   []string{},
			MatchedOutputs: []string{},
			Action:         rule.Action,
			Effect:         "not_applicable",
			Details:        "",
		}

		switch rule.Type {
		case "allow_variance":
			pattern := getStringParam(rule.Params, "output_pattern")
			applied := false
			violated := false

			for _, sr := range rep.Steps {
				if sr.Status == "ERROR" || sr.Status == "TIMEOUT" || sr.Status == "SKIPPED" {
					continue
				}
				for _, out := range sr.Outputs {
					key := sr.ID + ":" + out.Path
					if matchedOutputs[key] {
						continue
					}
					matched, _ := filepath.Match(pattern, out.Path)
					if !matched {
						continue
					}

					ruleResult.MatchedSteps = appendUnique(ruleResult.MatchedSteps, sr.ID)
					ruleResult.MatchedOutputs = append(ruleResult.MatchedOutputs, out.Path)
					matchedOutputs[key] = true

					outputIsNonDet := !out.CrossPassConsistent || (out.ReferenceMatch != nil && !*out.ReferenceMatch)

					switch rule.Action {
					case "allow":
						if outputIsNonDet {
							effectiveOutputStatus[key] = true
							applied = true
						}
					case "warn":
						if outputIsNonDet {
							eval.Warnings = append(eval.Warnings, fmt.Sprintf("rule %s: output %s in step %s is non-deterministic (warning)", rule.ID, out.Path, sr.ID))
							applied = true
						}
					case "require":
						// require means the output MUST be non-deterministic
						if !outputIsNonDet {
							// It's actually consistent - violation
							effectiveOutputStatus[key] = false
							violated = true
						}
					}
				}
			}

			if violated {
				ruleResult.Effect = "violation"
				ruleResult.Details = "required non-determinism not found"
			} else if applied {
				ruleResult.Effect = "applied"
				ruleResult.Details = "variance allowed for matched outputs"
			}

		case "min_consistency_rate":
			rate := getFloatParam(rule.Params, "rate")
			stepPattern := getStringParam(rule.Params, "step_pattern")
			applied := false
			violated := false

			for _, sr := range rep.Steps {
				if sr.Status == "ERROR" || sr.Status == "TIMEOUT" || sr.Status == "SKIPPED" {
					continue
				}
				stepMatched, _ := filepath.Match(stepPattern, sr.ID)
				if !stepMatched {
					continue
				}

				for _, out := range sr.Outputs {
					key := sr.ID + ":" + out.Path
					if matchedOutputs[key] {
						continue
					}

					ruleResult.MatchedSteps = appendUnique(ruleResult.MatchedSteps, sr.ID)
					ruleResult.MatchedOutputs = append(ruleResult.MatchedOutputs, out.Path)
					matchedOutputs[key] = true

					// Compute majority rate
					majorityRate := computeMajorityRate(out.Fingerprints)

					switch rule.Action {
					case "allow":
						if majorityRate >= rate {
							effectiveOutputStatus[key] = true
							applied = true
						}
					case "warn":
						if majorityRate >= rate {
							eval.Warnings = append(eval.Warnings, fmt.Sprintf("rule %s: output %s in step %s has majority rate %.2f (warning)", rule.ID, out.Path, sr.ID, majorityRate))
							applied = true
						}
					case "require":
						if majorityRate < rate {
							effectiveOutputStatus[key] = false
							violated = true
						} else {
							applied = true
						}
					}
				}
			}

			if violated {
				ruleResult.Effect = "violation"
				ruleResult.Details = fmt.Sprintf("consistency rate below required %.2f", rate)
			} else if applied {
				ruleResult.Effect = "applied"
				ruleResult.Details = fmt.Sprintf("consistency rate meets threshold %.2f", rate)
			}

		case "required_steps":
			steps := getStringSliceParam(rule.Params, "steps")
			for _, s := range steps {
				ruleResult.MatchedSteps = append(ruleResult.MatchedSteps, s)
				matchedSteps[s] = true
			}

			switch rule.Action {
			case "require":
				// All listed steps must PASS
				violated := false
				for _, s := range steps {
					requiredStepsMap[s] = true
					sr, ok := stepReports[s]
					if !ok {
						continue
					}
					if sr.Status == "FAIL" || sr.Status == "ERROR" || sr.Status == "TIMEOUT" {
						violated = true
					}
				}
				if violated {
					ruleResult.Effect = "violation"
					ruleResult.Details = "required step(s) not passing"
				} else {
					ruleResult.Effect = "applied"
					ruleResult.Details = "all required steps pass"
				}
			case "allow":
				// Unlisted steps that are FAIL/ERROR are forgiven
				for _, s := range steps {
					allowedNonRequired[s] = true
				}
				ruleResult.Effect = "applied"
				ruleResult.Details = "non-listed step failures forgiven"
			case "warn":
				ruleResult.Effect = "applied"
				ruleResult.Details = "required steps checked with warnings"
				for _, s := range steps {
					sr, ok := stepReports[s]
					if !ok {
						continue
					}
					if sr.Status != "PASS" {
						eval.Warnings = append(eval.Warnings, fmt.Sprintf("rule %s: required step %s has status %s", rule.ID, s, sr.Status))
					}
				}
			}

		case "ignore_steps":
			steps := getStringSliceParam(rule.Params, "steps")
			for _, s := range steps {
				ignoredSteps[s] = true
				ruleResult.MatchedSteps = append(ruleResult.MatchedSteps, s)
				matchedSteps[s] = true
			}
			ruleResult.Effect = "applied"
			ruleResult.Details = "steps excluded from policy evaluation"
		}

		sort.Strings(ruleResult.MatchedSteps)
		sort.Strings(ruleResult.MatchedOutputs)
		eval.RulesEvaluated = append(eval.RulesEvaluated, ruleResult)
	}

	// Compute effective step statuses
	effectiveStepStatus := make(map[string]string)
	for _, sr := range rep.Steps {
		if sr.Status == "ERROR" || sr.Status == "TIMEOUT" || sr.Status == "SKIPPED" {
			effectiveStepStatus[sr.ID] = sr.Status
			continue
		}

		// Recompute step status from effective output statuses
		anyFail := false
		for _, out := range sr.Outputs {
			key := sr.ID + ":" + out.Path
			if !effectiveOutputStatus[key] {
				anyFail = true
				break
			}
		}

		if anyFail {
			// Under lenient default, steps with no matching rule that are FAIL become WARN-equivalent (treated as PASS for policy)
			if p.DefaultAction == "lenient" && !hasMatchedOutput(&sr, matchedOutputs) {
				effectiveStepStatus[sr.ID] = "PASS"
			} else {
				effectiveStepStatus[sr.ID] = "FAIL"
			}
		} else {
			effectiveStepStatus[sr.ID] = "PASS"
		}
	}

	// Populate effective_step_statuses in the report (only steps that differ or matched by a rule)
	for _, sr := range rep.Steps {
		effective := effectiveStepStatus[sr.ID]
		if effective != sr.Status || matchedSteps[sr.ID] || hasMatchedOutput(&sr, matchedOutputs) {
			eval.EffectiveStepStatuses[sr.ID] = effective
		}
	}

	// Compute policy_overall_status
	eval.PolicyOverallStatus = "PASS"

	for _, sr := range rep.Steps {
		if ignoredSteps[sr.ID] {
			continue
		}

		effective := effectiveStepStatus[sr.ID]

		// For required_steps with "allow" action: unlisted steps' failures are forgiven
		if len(allowedNonRequired) > 0 {
			// If there's an allow required_steps rule, only the listed steps matter
			// unlisted steps that fail are forgiven
			listed := false
			for s := range allowedNonRequired {
				if s == sr.ID {
					listed = true
					break
				}
			}
			if !listed && (effective == "FAIL" || effective == "ERROR") {
				// This step's failure is forgiven under the allow rule
				continue
			}
		}

		switch effective {
		case "ERROR":
			eval.PolicyOverallStatus = "ERROR"
		case "TIMEOUT":
			if eval.PolicyOverallStatus != "ERROR" {
				eval.PolicyOverallStatus = "ERROR"
			}
		case "FAIL":
			if eval.PolicyOverallStatus != "ERROR" {
				eval.PolicyOverallStatus = "FAIL"
			}
		}
	}

	// Check for violations from require rules
	for _, r := range eval.RulesEvaluated {
		if r.Effect == "violation" {
			if eval.PolicyOverallStatus == "PASS" {
				eval.PolicyOverallStatus = "FAIL"
			}
		}
	}

	if eval.Warnings == nil {
		eval.Warnings = []string{}
	}
	if eval.RulesEvaluated == nil {
		eval.RulesEvaluated = []RuleEvalResult{}
	}

	return eval
}

func hasMatchedOutput(sr *report.StepReport, matchedOutputs map[string]bool) bool {
	for _, out := range sr.Outputs {
		key := sr.ID + ":" + out.Path
		if matchedOutputs[key] {
			return true
		}
	}
	return false
}

func computeMajorityRate(fingerprints []string) float64 {
	if len(fingerprints) == 0 {
		return 1.0
	}
	counts := make(map[string]int)
	for _, fp := range fingerprints {
		counts[fp]++
	}
	maxCount := 0
	for _, c := range counts {
		if c > maxCount {
			maxCount = c
		}
	}
	return float64(maxCount) / float64(len(fingerprints))
}

func getStringParam(params map[string]interface{}, key string) string {
	v, ok := params[key]
	if !ok {
		return ""
	}
	s, ok := v.(string)
	if !ok {
		return ""
	}
	return s
}

func getFloatParam(params map[string]interface{}, key string) float64 {
	v, ok := params[key]
	if !ok {
		return 0
	}
	switch val := v.(type) {
	case float64:
		return val
	case float32:
		return float64(val)
	case int:
		return float64(val)
	}
	return 0
}

func getStringSliceParam(params map[string]interface{}, key string) []string {
	v, ok := params[key]
	if !ok {
		return nil
	}
	arr, ok := v.([]interface{})
	if !ok {
		return nil
	}
	result := make([]string, 0, len(arr))
	for _, item := range arr {
		if s, ok := item.(string); ok {
			result = append(result, s)
		}
	}
	return result
}

func appendUnique(slice []string, val string) []string {
	for _, s := range slice {
		if s == val {
			return slice
		}
	}
	return append(slice, val)
}
GOEOF

###############################################################################
# internal/diff/diff.go - Diff subcommand implementation
###############################################################################
cat > internal/diff/diff.go << 'GOEOF'
package diff

import (
	"encoding/json"
	"fmt"
	"os"
	"sort"
	"strings"
	"time"
)

// Status rank for transition detection: PASS(4) > FAIL(3) > ERROR(2) > TIMEOUT(1) > SKIPPED(0)
var statusRank = map[string]int{
	"PASS":    4,
	"FAIL":    3,
	"ERROR":   2,
	"TIMEOUT": 1,
	"SKIPPED": 0,
}

// ReportSummaryInfo is a minimal report struct for reading input JSONs
type ReportSummaryInfo struct {
	ManifestName    string       `json:"manifest_name"`
	ManifestVersion string       `json:"manifest_version"`
	OverallStatus   string       `json:"overall_status"`
	Timestamp       string       `json:"timestamp"`
	Steps           []ReportStep `json:"steps"`
}

type ReportStep struct {
	ID      string         `json:"id"`
	Status  string         `json:"status"`
	Outputs []ReportOutput `json:"outputs"`
}

type ReportOutput struct {
	Path                string   `json:"path"`
	Fingerprints        []string `json:"fingerprints"`
	CrossPassConsistent bool     `json:"cross_pass_consistent"`
	ReferenceMatch      *bool    `json:"reference_match"`
}

// DiffResult is the JSON output schema
type DiffResult struct {
	Baseline            DiffReportInfo   `json:"baseline"`
	Current             DiffReportInfo   `json:"current"`
	ComparisonTimestamp string           `json:"comparison_timestamp"`
	StatusTransition    StatusTransition `json:"status_transition"`
	StepChanges         []StepChange     `json:"step_changes"`
	Summary             DiffSummary      `json:"summary"`
}

type DiffReportInfo struct {
	ManifestName    string `json:"manifest_name"`
	ManifestVersion string `json:"manifest_version"`
	OverallStatus   string `json:"overall_status"`
	Timestamp       string `json:"timestamp"`
}

type StatusTransition struct {
	From string `json:"from"`
	To   string `json:"to"`
	Type string `json:"type"`
}

type StepChange struct {
	StepID           string         `json:"step_id"`
	ChangeType       string         `json:"change_type"`
	BaselineStatus   *string        `json:"baseline_status"`
	CurrentStatus    *string        `json:"current_status"`
	StatusTransition *string        `json:"status_transition"`
	OutputChanges    []OutputChange `json:"output_changes"`
}

type OutputChange struct {
	Path       string              `json:"path"`
	ChangeType string              `json:"change_type"`
	Details    OutputChangeDetails `json:"details"`
}

type OutputChangeDetails struct {
	BaselineFingerprints   *[]string `json:"baseline_fingerprints"`
	CurrentFingerprints    *[]string `json:"current_fingerprints"`
	BaselineConsistent     *bool     `json:"baseline_consistent"`
	CurrentConsistent      *bool     `json:"current_consistent"`
	BaselineReferenceMatch *bool     `json:"baseline_reference_match"`
	CurrentReferenceMatch  *bool     `json:"current_reference_match"`
}

type DiffSummary struct {
	StepsAdded         int `json:"steps_added"`
	StepsRemoved       int `json:"steps_removed"`
	StepsModified      int `json:"steps_modified"`
	StepsUnchanged     int `json:"steps_unchanged"`
	Regressions        int `json:"regressions"`
	Improvements       int `json:"improvements"`
	TotalOutputChanges int `json:"total_output_changes"`
}

// RunDiff reads two report files and produces a diff
func RunDiff(baselinePath, currentPath, format string) int {
	// Validate inputs exist
	baselineData, err := os.ReadFile(baselinePath)
	if err != nil {
		if os.IsNotExist(err) {
			fmt.Fprintf(os.Stderr, "error: diff baseline not found: %s\n", baselinePath)
		} else {
			fmt.Fprintf(os.Stderr, "error: diff baseline not found: %s\n", baselinePath)
		}
		return 2
	}

	currentData, err := os.ReadFile(currentPath)
	if err != nil {
		if os.IsNotExist(err) {
			fmt.Fprintf(os.Stderr, "error: diff current not found: %s\n", currentPath)
		} else {
			fmt.Fprintf(os.Stderr, "error: diff current not found: %s\n", currentPath)
		}
		return 2
	}

	// Parse JSON
	var baseline ReportSummaryInfo
	if err := json.Unmarshal(baselineData, &baseline); err != nil {
		fmt.Fprintf(os.Stderr, "error: invalid report: %s: %s\n", baselinePath, err.Error())
		return 2
	}

	var current ReportSummaryInfo
	if err := json.Unmarshal(currentData, &current); err != nil {
		fmt.Fprintf(os.Stderr, "error: invalid report: %s: %s\n", currentPath, err.Error())
		return 2
	}

	// Validate reports have required fields
	if baseline.ManifestName == "" || baseline.OverallStatus == "" || baseline.Steps == nil {
		fmt.Fprintf(os.Stderr, "error: invalid report: %s: missing required fields (manifest_name, overall_status, steps)\n", baselinePath)
		return 2
	}
	if current.ManifestName == "" || current.OverallStatus == "" || current.Steps == nil {
		fmt.Fprintf(os.Stderr, "error: invalid report: %s: missing required fields (manifest_name, overall_status, steps)\n", currentPath)
		return 2
	}

	// Build the diff
	result := buildDiff(&baseline, &current)

	// Output
	switch format {
	case "json":
		data, _ := json.MarshalIndent(result, "", "  ")
		fmt.Println(string(data))
	case "text":
		printTextDiff(result)
	default:
		fmt.Fprintf(os.Stderr, "error: unknown format: %s\n", format)
		return 2
	}

	// Exit code: 1 if regressions, 0 otherwise
	if result.Summary.Regressions > 0 {
		return 1
	}
	return 0
}

func buildDiff(baseline, current *ReportSummaryInfo) *DiffResult {
	result := &DiffResult{
		Baseline: DiffReportInfo{
			ManifestName:    baseline.ManifestName,
			ManifestVersion: baseline.ManifestVersion,
			OverallStatus:   baseline.OverallStatus,
			Timestamp:       baseline.Timestamp,
		},
		Current: DiffReportInfo{
			ManifestName:    current.ManifestName,
			ManifestVersion: current.ManifestVersion,
			OverallStatus:   current.OverallStatus,
			Timestamp:       current.Timestamp,
		},
		ComparisonTimestamp: time.Now().UTC().Format(time.RFC3339),
		StepChanges:         []StepChange{},
	}

	// Overall status transition
	result.StatusTransition = computeTransition(baseline.OverallStatus, current.OverallStatus)

	// Build step maps
	baselineSteps := make(map[string]*ReportStep)
	for i := range baseline.Steps {
		baselineSteps[baseline.Steps[i].ID] = &baseline.Steps[i]
	}
	currentSteps := make(map[string]*ReportStep)
	for i := range current.Steps {
		currentSteps[current.Steps[i].ID] = &current.Steps[i]
	}

	// Collect all step IDs
	allStepIDs := make(map[string]bool)
	for id := range baselineSteps {
		allStepIDs[id] = true
	}
	for id := range currentSteps {
		allStepIDs[id] = true
	}

	// Sort step IDs alphabetically
	sortedIDs := make([]string, 0, len(allStepIDs))
	for id := range allStepIDs {
		sortedIDs = append(sortedIDs, id)
	}
	sort.Strings(sortedIDs)

	for _, stepID := range sortedIDs {
		bStep, inBaseline := baselineSteps[stepID]
		cStep, inCurrent := currentSteps[stepID]

		sc := StepChange{
			StepID:        stepID,
			OutputChanges: []OutputChange{},
		}

		if !inBaseline && inCurrent {
			// Added
			sc.ChangeType = "added"
			sc.CurrentStatus = &cStep.Status
			sc.BaselineStatus = nil
			sc.StatusTransition = nil
			result.Summary.StepsAdded++
		} else if inBaseline && !inCurrent {
			// Removed
			sc.ChangeType = "removed"
			sc.BaselineStatus = &bStep.Status
			sc.CurrentStatus = nil
			sc.StatusTransition = nil
			result.Summary.StepsRemoved++
		} else {
			// Both present - compare
			sc.BaselineStatus = &bStep.Status
			sc.CurrentStatus = &cStep.Status

			// Check for modifications
			outputChanges := compareOutputs(bStep, cStep)
			sc.OutputChanges = outputChanges

			statusChanged := bStep.Status != cStep.Status
			hasOutputChanges := false
			for _, oc := range outputChanges {
				if oc.ChangeType != "unchanged" {
					hasOutputChanges = true
					break
				}
			}

			if statusChanged || hasOutputChanges {
				sc.ChangeType = "modified"
				result.Summary.StepsModified++
			} else {
				sc.ChangeType = "unchanged"
				result.Summary.StepsUnchanged++
			}

			// Status transition
			trans := computeStepTransition(bStep.Status, cStep.Status)
			sc.StatusTransition = &trans

			if trans == "regression" {
				result.Summary.Regressions++
			} else if trans == "improvement" {
				result.Summary.Improvements++
			}
		}

		// Count total output changes
		for _, oc := range sc.OutputChanges {
			if oc.ChangeType != "unchanged" {
				result.Summary.TotalOutputChanges++
			}
		}

		result.StepChanges = append(result.StepChanges, sc)
	}

	return result
}

func compareOutputs(baseline, current *ReportStep) []OutputChange {
	baselineOutputs := make(map[string]*ReportOutput)
	for i := range baseline.Outputs {
		baselineOutputs[baseline.Outputs[i].Path] = &baseline.Outputs[i]
	}
	currentOutputs := make(map[string]*ReportOutput)
	for i := range current.Outputs {
		currentOutputs[current.Outputs[i].Path] = &current.Outputs[i]
	}

	// Collect all output paths
	allPaths := make(map[string]bool)
	for p := range baselineOutputs {
		allPaths[p] = true
	}
	for p := range currentOutputs {
		allPaths[p] = true
	}

	sortedPaths := make([]string, 0, len(allPaths))
	for p := range allPaths {
		sortedPaths = append(sortedPaths, p)
	}
	sort.Strings(sortedPaths)

	changes := []OutputChange{}
	for _, path := range sortedPaths {
		bOut, inBaseline := baselineOutputs[path]
		cOut, inCurrent := currentOutputs[path]

		oc := OutputChange{
			Path:    path,
			Details: OutputChangeDetails{},
		}

		if !inBaseline && inCurrent {
			oc.ChangeType = "added"
			fps := make([]string, len(cOut.Fingerprints))
			copy(fps, cOut.Fingerprints)
			oc.Details.CurrentFingerprints = &fps
			cc := cOut.CrossPassConsistent
			oc.Details.CurrentConsistent = &cc
			oc.Details.CurrentReferenceMatch = cOut.ReferenceMatch
		} else if inBaseline && !inCurrent {
			oc.ChangeType = "removed"
			fps := make([]string, len(bOut.Fingerprints))
			copy(fps, bOut.Fingerprints)
			oc.Details.BaselineFingerprints = &fps
			bc := bOut.CrossPassConsistent
			oc.Details.BaselineConsistent = &bc
			oc.Details.BaselineReferenceMatch = bOut.ReferenceMatch
		} else {
			// Both present - determine change type with priority
			// Priority: fingerprint_changed > consistency_changed > reference_changed > unchanged
			bFPs := make([]string, len(bOut.Fingerprints))
			copy(bFPs, bOut.Fingerprints)
			cFPs := make([]string, len(cOut.Fingerprints))
			copy(cFPs, cOut.Fingerprints)
			oc.Details.BaselineFingerprints = &bFPs
			oc.Details.CurrentFingerprints = &cFPs
			bc := bOut.CrossPassConsistent
			cc := cOut.CrossPassConsistent
			oc.Details.BaselineConsistent = &bc
			oc.Details.CurrentConsistent = &cc
			oc.Details.BaselineReferenceMatch = bOut.ReferenceMatch
			oc.Details.CurrentReferenceMatch = cOut.ReferenceMatch

			// Check fingerprint change (compare first fingerprint)
			fpChanged := false
			if len(bOut.Fingerprints) > 0 && len(cOut.Fingerprints) > 0 {
				if bOut.Fingerprints[0] != cOut.Fingerprints[0] {
					fpChanged = true
				}
			} else if len(bOut.Fingerprints) != len(cOut.Fingerprints) {
				fpChanged = true
			}

			consistencyChanged := bOut.CrossPassConsistent != cOut.CrossPassConsistent

			referenceChanged := false
			if bOut.ReferenceMatch != nil && cOut.ReferenceMatch != nil {
				referenceChanged = *bOut.ReferenceMatch != *cOut.ReferenceMatch
			} else if (bOut.ReferenceMatch == nil) != (cOut.ReferenceMatch == nil) {
				referenceChanged = true
			}

			if fpChanged {
				oc.ChangeType = "fingerprint_changed"
			} else if consistencyChanged {
				oc.ChangeType = "consistency_changed"
			} else if referenceChanged {
				oc.ChangeType = "reference_changed"
			} else {
				oc.ChangeType = "unchanged"
			}
		}

		changes = append(changes, oc)
	}

	return changes
}

func computeTransition(fromStatus, toStatus string) StatusTransition {
	st := StatusTransition{
		From: fromStatus,
		To:   toStatus,
	}
	fromRank := statusRank[fromStatus]
	toRank := statusRank[toStatus]
	if toRank < fromRank {
		st.Type = "regression"
	} else if toRank > fromRank {
		st.Type = "improvement"
	} else {
		st.Type = "unchanged"
	}
	return st
}

func computeStepTransition(fromStatus, toStatus string) string {
	fromRank := statusRank[fromStatus]
	toRank := statusRank[toStatus]
	if toRank < fromRank {
		return "regression"
	} else if toRank > fromRank {
		return "improvement"
	}
	return "unchanged"
}

func printTextDiff(result *DiffResult) {
	fmt.Println("Verification Report Diff")
	fmt.Println("========================")
	fmt.Printf("Baseline: %s@%s (%s) at %s\n",
		result.Baseline.ManifestName,
		result.Baseline.ManifestVersion,
		result.Baseline.OverallStatus,
		result.Baseline.Timestamp)
	fmt.Printf("Current:  %s@%s (%s) at %s\n",
		result.Current.ManifestName,
		result.Current.ManifestVersion,
		result.Current.OverallStatus,
		result.Current.Timestamp)

	fromSym := "\u2192"
	fmt.Printf("Overall:  %s %s %s [%s]\n",
		result.StatusTransition.From,
		fromSym,
		result.StatusTransition.To,
		result.StatusTransition.Type)
	fmt.Println()
	fmt.Println("Step Changes:")

	for _, sc := range result.StepChanges {
		switch sc.ChangeType {
		case "added":
			status := ""
			if sc.CurrentStatus != nil {
				status = *sc.CurrentStatus
			}
			fmt.Printf("  + %s [%s]\n", sc.StepID, status)
		case "removed":
			status := ""
			if sc.BaselineStatus != nil {
				status = *sc.BaselineStatus
			}
			fmt.Printf("  - %s [%s]\n", sc.StepID, status)
		case "modified":
			if sc.StatusTransition != nil && *sc.StatusTransition != "unchanged" {
				bStatus := ""
				cStatus := ""
				if sc.BaselineStatus != nil {
					bStatus = *sc.BaselineStatus
				}
				if sc.CurrentStatus != nil {
					cStatus = *sc.CurrentStatus
				}
				fmt.Printf("  ~ %s [%s %s %s]\n", sc.StepID, bStatus, fromSym, cStatus)
			} else {
				bStatus := ""
				if sc.BaselineStatus != nil {
					bStatus = *sc.BaselineStatus
				}
				fmt.Printf("  ~ %s [%s]\n", sc.StepID, bStatus)
			}
			// Show output changes for modified steps
			for _, oc := range sc.OutputChanges {
				if oc.ChangeType != "unchanged" {
					changeDesc := strings.ReplaceAll(oc.ChangeType, "_", " ")
					fmt.Printf("    Output: %s \u2014 %s\n", oc.Path, changeDesc)
				}
			}
		case "unchanged":
			fmt.Printf("  = %s\n", sc.StepID)
		}
	}

	fmt.Println()
	fmt.Printf("Summary: %d added, %d removed, %d modified, %d unchanged\n",
		result.Summary.StepsAdded,
		result.Summary.StepsRemoved,
		result.Summary.StepsModified,
		result.Summary.StepsUnchanged)
	fmt.Printf("         %d regressions, %d improvements\n",
		result.Summary.Regressions,
		result.Summary.Improvements)
}
GOEOF

###############################################################################
# Update internal/report/reporter.go - Add PolicyEvaluation field
###############################################################################
cat > internal/report/reporter.go << 'GOEOF'
package report

import (
	"encoding/json"
	"strings"
	"time"

	"repro-verify/internal/graph"
	"repro-verify/internal/manifest"
	"repro-verify/internal/verify"
)

type Report struct {
	ManifestName       string              `json:"manifest_name"`
	ManifestVersion    string              `json:"manifest_version"`
	Timestamp          string              `json:"timestamp"`
	OverallStatus      string              `json:"overall_status"`
	VerificationConfig VerificationConfig  `json:"verification_config"`
	EnvironmentConfig  EnvironmentConfig   `json:"environment_config"`
	Steps              []StepReport        `json:"steps"`
	DependencyAnalysis DependencyAnalysis  `json:"dependency_analysis"`
	NonDetHints        []NonDetHint        `json:"non_determinism_hints"`
	Summary            Summary             `json:"summary"`
	PolicyEvaluation   json.RawMessage     `json:"policy_evaluation,omitempty"`
}

type VerificationConfig struct {
	Passes        int       `json:"passes"`
	Algorithm     string    `json:"algorithm"`
	Mode          string    `json:"mode"`
	TargetedSteps *[]string `json:"targeted_steps"`
}

type EnvironmentConfig struct {
	Locale              string   `json:"locale"`
	Timezone            string   `json:"timezone"`
	Seed                *int     `json:"seed"`
	NormalizePaths      bool     `json:"normalize_paths"`
	NormalizeTimestamps bool     `json:"normalize_timestamps"`
	BlockedEnvVars      []string `json:"blocked_env_vars"`
}

type StepReport struct {
	ID             string         `json:"id"`
	ExecutionOrder int            `json:"execution_order"`
	Status         string         `json:"status"`
	Outputs        []OutputReport `json:"outputs"`
	TimingMs       []int64        `json:"timing_ms"`
	ErrorMessage   *string        `json:"error_message"`
}

type OutputReport struct {
	Path                string   `json:"path"`
	Fingerprints        []string `json:"fingerprints"`
	Reference           *string  `json:"reference"`
	ReferenceMatch      *bool    `json:"reference_match"`
	CrossPassConsistent bool     `json:"cross_pass_consistent"`
	VarianceDetail      *string  `json:"variance_detail"`
}

type DependencyAnalysis struct {
	TopoOrder      []string   `json:"topological_order"`
	ParallelGroups [][]string `json:"parallel_groups"`
	CriticalPath   []string   `json:"critical_path"`
	TotalSteps     int        `json:"total_steps"`
	MaxParallelism int        `json:"max_parallelism"`
}

type NonDetHint struct {
	Output   string `json:"output"`
	StepID   string `json:"step_id"`
	HintType string `json:"hint_type"`
	Detail   string `json:"detail"`
}

type Summary struct {
	TotalOutputs        int `json:"total_outputs"`
	ConsistentOutputs   int `json:"consistent_outputs"`
	InconsistentOutputs int `json:"inconsistent_outputs"`
	ReferenceMatches    int `json:"reference_matches"`
	ReferenceMismatches int `json:"reference_mismatches"`
	StepsPassed         int `json:"steps_passed"`
	StepsFailed         int `json:"steps_failed"`
	StepsError          int `json:"steps_error"`
	StepsSkipped        int `json:"steps_skipped"`
	StepsTimeout        int `json:"steps_timeout"`
}

func Generate(m *manifest.Manifest, dag *graph.DAG, results *verify.VerifyResults, targetSteps []string) *Report {
	r := &Report{
		ManifestName:    m.Name,
		ManifestVersion: m.Version,
		Timestamp:       time.Now().UTC().Format(time.RFC3339),
		VerificationConfig: VerificationConfig{
			Passes:    m.Verification.Passes,
			Algorithm: m.Verification.Algorithm,
			Mode:      m.Verification.Mode,
		},
		EnvironmentConfig: EnvironmentConfig{
			Locale:              m.Environment.Locale,
			Timezone:            m.Environment.Timezone,
			Seed:                m.Environment.Seed,
			NormalizePaths:      m.Environment.NormalizePaths,
			NormalizeTimestamps: m.Environment.NormalizeTimestamps,
			BlockedEnvVars:      m.Environment.BlockedEnvVars,
		},
	}

	if r.EnvironmentConfig.BlockedEnvVars == nil {
		r.EnvironmentConfig.BlockedEnvVars = []string{}
	}

	if m.Verification.Mode == "targeted" && len(targetSteps) > 0 {
		r.VerificationConfig.TargetedSteps = &targetSteps
	}

	// Dependency analysis
	maxPar := 0
	for _, g := range dag.ParallelGroups {
		if len(g) > maxPar {
			maxPar = len(g)
		}
	}
	r.DependencyAnalysis = DependencyAnalysis{
		TopoOrder:      dag.TopoOrder,
		ParallelGroups: dag.ParallelGroups,
		CriticalPath:   dag.CriticalPath,
		TotalSteps:     len(dag.Nodes),
		MaxParallelism: maxPar,
	}

	// Build step reports
	hasError := false
	hasFail := false
	stepsToVerify := make(map[string]bool)
	if m.Verification.Mode == "targeted" && len(targetSteps) > 0 {
		for _, t := range targetSteps {
			stepsToVerify[t] = true
		}
	} else {
		for _, n := range dag.Nodes {
			stepsToVerify[n] = true
		}
	}

	execOrder := 0
	for _, stepID := range dag.TopoOrder {
		step := results.StepMap[stepID]
		sr := StepReport{
			ID: stepID,
		}

		if results.SkippedSteps[stepID] {
			sr.Status = "SKIPPED"
			sr.ExecutionOrder = 0
			sr.Outputs = []OutputReport{}
			sr.TimingMs = []int64{}
			r.Steps = append(r.Steps, sr)
			r.Summary.StepsSkipped++
			continue
		}

		execOrder++
		sr.ExecutionOrder = execOrder

		// Collect timing and outputs from all passes
		var timings []int64
		outputFPs := make(map[string][]string) // output path -> fingerprints per pass
		stepStatus := "PASS"

		for _, pass := range results.Passes {
			spr, ok := pass.StepResults[stepID]
			if !ok {
				continue
			}
			timings = append(timings, spr.ExecResult.TimingMs)

			if spr.ExecResult.Status == "TIMEOUT" {
				stepStatus = "TIMEOUT"
				errMsg := spr.ExecResult.Error
				sr.ErrorMessage = &errMsg
			} else if spr.ExecResult.Status == "ERROR" {
				stepStatus = "ERROR"
				errMsg := spr.ExecResult.Error
				sr.ErrorMessage = &errMsg
			}

			for outPath, fp := range spr.OutputFPs {
				outputFPs[outPath] = append(outputFPs[outPath], fp)
			}
		}
		sr.TimingMs = timings
		if sr.TimingMs == nil {
			sr.TimingMs = []int64{}
		}

		// Build output reports
		for _, out := range step.Outputs {
			or := OutputReport{
				Path:         out,
				Fingerprints: outputFPs[out],
			}
			if or.Fingerprints == nil {
				or.Fingerprints = []string{}
			}

			// Cross-pass consistency
			if len(or.Fingerprints) <= 1 {
				or.CrossPassConsistent = true
			} else {
				consistent := true
				for i := 1; i < len(or.Fingerprints); i++ {
					if or.Fingerprints[i] != or.Fingerprints[0] {
						consistent = false
						break
					}
				}
				or.CrossPassConsistent = consistent
			}

			// Reference matching
			if ref, ok := m.References[out]; ok {
				or.Reference = &ref
				if len(or.Fingerprints) > 0 {
					match := or.Fingerprints[0] == ref
					or.ReferenceMatch = &match
					if !match && stepsToVerify[stepID] {
						hasFail = true
					}
				}
			}

			if !or.CrossPassConsistent && stepsToVerify[stepID] {
				hasFail = true
				hint := verify.DetectHintType(out, or.Fingerprints, step, &m.Environment)
				detail := "output fingerprints differ across verification passes"
				or.VarianceDetail = &detail
				r.NonDetHints = append(r.NonDetHints, NonDetHint{
					Output:   out,
					StepID:   stepID,
					HintType: hint,
					Detail:   detail,
				})
			}

			sr.Outputs = append(sr.Outputs, or)
		}
		if sr.Outputs == nil {
			sr.Outputs = []OutputReport{}
		}

		// Determine final step status
		if stepStatus == "TIMEOUT" {
			sr.Status = "TIMEOUT"
			hasError = true
			r.Summary.StepsTimeout++
		} else if stepStatus == "ERROR" {
			sr.Status = "ERROR"
			hasError = true
			r.Summary.StepsError++
		} else if stepsToVerify[stepID] {
			// Check if any output failed
			failed := false
			for _, out := range sr.Outputs {
				if !out.CrossPassConsistent {
					failed = true
				}
				if out.ReferenceMatch != nil && !*out.ReferenceMatch {
					failed = true
				}
			}
			if failed {
				sr.Status = "FAIL"
				r.Summary.StepsFailed++
			} else {
				sr.Status = "PASS"
				r.Summary.StepsPassed++
			}
		} else {
			// Executed but not verified (targeted mode dependency)
			sr.Status = "PASS"
			r.Summary.StepsPassed++
		}

		r.Steps = append(r.Steps, sr)
	}

	// Compute summary
	for _, sr := range r.Steps {
		for _, out := range sr.Outputs {
			r.Summary.TotalOutputs++
			if out.CrossPassConsistent {
				r.Summary.ConsistentOutputs++
			} else {
				r.Summary.InconsistentOutputs++
			}
			if out.ReferenceMatch != nil {
				if *out.ReferenceMatch {
					r.Summary.ReferenceMatches++
				} else {
					r.Summary.ReferenceMismatches++
				}
			}
		}
	}

	if r.NonDetHints == nil {
		r.NonDetHints = []NonDetHint{}
	}

	// Overall status
	if hasError {
		r.OverallStatus = "ERROR"
	} else if hasFail {
		r.OverallStatus = "FAIL"
	} else {
		r.OverallStatus = "PASS"
	}

	return r
}

func Marshal(r *Report) ([]byte, error) {
	return json.MarshalIndent(r, "", "  ")
}

// Ensure import is used
var _ = strings.Contains
GOEOF

###############################################################################
# Rewrite cmd/repro-verify/main.go - Add diff subcommand and policy integration
###############################################################################
cat > cmd/repro-verify/main.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"os"
	"strings"

	"repro-verify/internal/diff"
	"repro-verify/internal/engine"
	"repro-verify/internal/fingerprint"
	"repro-verify/internal/graph"
	"repro-verify/internal/manifest"
	"repro-verify/internal/policy"
	"repro-verify/internal/report"
	"repro-verify/internal/verify"
)

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: repro-verify <verify|fingerprint|graph|diff> [args]")
		os.Exit(2)
	}
	switch os.Args[1] {
	case "verify":
		runVerify(os.Args[2:])
	case "fingerprint":
		runFingerprint(os.Args[2:])
	case "graph":
		runGraph(os.Args[2:])
	case "diff":
		runDiff(os.Args[2:])
	default:
		fmt.Fprintf(os.Stderr, "unknown command: %s\n", os.Args[1])
		os.Exit(2)
	}
}

func runVerify(args []string) {
	var manifestPath, steps, cacheDir, pipelineRoot string
	pipelineRoot = "."
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--steps":
			i++; steps = args[i]
		case "--cache-dir":
			i++; cacheDir = args[i]
		case "--pipeline-root":
			i++; pipelineRoot = args[i]
		default:
			if manifestPath == "" {
				manifestPath = args[i]
			} else {
				fmt.Fprintf(os.Stderr, "unexpected argument: %s\n", args[i])
				os.Exit(2)
			}
		}
		i++
	}
	if manifestPath == "" {
		fmt.Fprintln(os.Stderr, "usage: repro-verify verify <manifest.json> [flags]")
		os.Exit(2)
	}

	m, err := manifest.Load(manifestPath)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	if err := manifest.Validate(m); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}

	dag, err := graph.Build(m.Steps)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}

	var targetSteps []string
	if steps != "" {
		targetSteps = strings.Split(steps, ",")
	}

	results, err := verify.Run(m, dag, pipelineRoot, targetSteps, cacheDir)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}

	rep := report.Generate(m, dag, results, targetSteps)

	// If policy is defined, evaluate it and attach to report
	var policyEval *policy.PolicyEvaluation
	if m.Policy != nil {
		policyEval = policy.Evaluate(m, rep)
		// Serialize policy evaluation and attach as RawMessage
		evalData, _ := json.Marshal(policyEval)
		rawMsg := json.RawMessage(evalData)
		rep.PolicyEvaluation = rawMsg
	}

	out, _ := report.Marshal(rep)
	fmt.Println(string(out))

	// Exit code: if policy present, use policy_overall_status; otherwise use raw overall_status
	if policyEval != nil {
		switch policyEval.PolicyOverallStatus {
		case "PASS":
			os.Exit(0)
		case "FAIL":
			os.Exit(1)
		default:
			os.Exit(2)
		}
	}

	switch rep.OverallStatus {
	case "PASS":
		os.Exit(0)
	case "FAIL":
		os.Exit(1)
	default:
		os.Exit(2)
	}
}

func runFingerprint(args []string) {
	algo := "sha256"
	var filePath string
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--algorithm":
			i++; algo = args[i]
		default:
			if filePath == "" {
				filePath = args[i]
			}
		}
		i++
	}
	if filePath == "" {
		fmt.Fprintln(os.Stderr, "usage: repro-verify fingerprint <file> [--algorithm sha256|blake2b]")
		os.Exit(2)
	}
	fp, err := fingerprint.File(filePath, algo)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: %v\n", err)
		os.Exit(2)
	}
	fmt.Println(fp)
}

func runGraph(args []string) {
	format := "json"
	var manifestPath string
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--format":
			i++; format = args[i]
		default:
			if manifestPath == "" {
				manifestPath = args[i]
			}
		}
		i++
	}
	if manifestPath == "" {
		fmt.Fprintln(os.Stderr, "usage: repro-verify graph <manifest.json> [--format json|dot]")
		os.Exit(2)
	}
	m, err := manifest.Load(manifestPath)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	if err := manifest.Validate(m); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	dag, err := graph.Build(m.Steps)
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(2)
	}
	switch format {
	case "json":
		out := graph.ToJSON(dag, m.Name)
		fmt.Println(string(out))
	case "dot":
		out := graph.ToDOT(dag, m.Name)
		fmt.Println(out)
	default:
		fmt.Fprintf(os.Stderr, "unknown format: %s\n", format)
		os.Exit(2)
	}
}

func runDiff(args []string) {
	format := "json"
	var positional []string
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--format":
			i++
			if i < len(args) {
				format = args[i]
			}
		default:
			positional = append(positional, args[i])
		}
		i++
	}
	if len(positional) < 2 {
		fmt.Fprintln(os.Stderr, "usage: repro-verify diff <baseline.json> <current.json> [--format json|text]")
		os.Exit(2)
	}
	exitCode := diff.RunDiff(positional[0], positional[1], format)
	os.Exit(exitCode)
}

func init() {
	_ = engine.Execute // ensure import
}
GOEOF

###############################################################################
# Build the tool
###############################################################################
cd /app && go build -o repro-verify ./cmd/repro-verify
