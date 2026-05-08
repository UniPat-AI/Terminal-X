#!/usr/bin/env bash
set -euo pipefail

cd /app

# Create new package directory for trend subcommand
mkdir -p internal/trend

###############################################################################
# Fix 1: internal/diff/diff.go — Ensure exit code 1 when regressions >= 1
#
# The RunDiff function must return:
#   0 — no regressions
#   1 — regressions >= 1
#   2 — error
#
# We rewrite the entire file to guarantee correctness.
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

// RunDiff reads two report files and produces a diff.
// Returns: 0 (no regressions), 1 (regressions >= 1), 2 (error).
func RunDiff(baselinePath, currentPath, format string) int {
	// Validate inputs exist
	baselineData, err := os.ReadFile(baselinePath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: diff baseline not found: %s\n", baselinePath)
		return 2
	}

	currentData, err := os.ReadFile(currentPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "error: diff current not found: %s\n", currentPath)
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

	// FIXED: Exit code 1 when regressions >= 1, 0 otherwise
	if result.Summary.Regressions >= 1 {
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

			// Check fingerprint change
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
# Carry forward: internal/summary/summary.go — Summary subcommand
###############################################################################
cat > internal/summary/summary.go << 'GOEOF'
package summary

import (
	"encoding/json"
	"fmt"
	"os"
	"time"
)

// InputReport is the minimal structure we need from a verification report JSON
type InputReport struct {
	ManifestName    string      `json:"manifest_name"`
	ManifestVersion string      `json:"manifest_version"`
	OverallStatus   string      `json:"overall_status"`
	Steps           []InputStep `json:"steps"`
}

type InputStep struct {
	ID     string `json:"id"`
	Status string `json:"status"`
}

// SummaryOutput is the JSON output schema
type SummaryOutput struct {
	SummaryTimestamp string          `json:"summary_timestamp"`
	Reports         []ReportSummary `json:"reports"`
	Aggregate       Aggregate       `json:"aggregate"`
}

type ReportSummary struct {
	File            string  `json:"file"`
	ManifestName    string  `json:"manifest_name"`
	ManifestVersion string  `json:"manifest_version"`
	OverallStatus   string  `json:"overall_status"`
	StepCount       int     `json:"step_count"`
	PassCount       int     `json:"pass_count"`
	FailCount       int     `json:"fail_count"`
	PassRate        float64 `json:"pass_rate"`
}

type Aggregate struct {
	TotalReports    int     `json:"total_reports"`
	TotalSteps      int     `json:"total_steps"`
	TotalPass       int     `json:"total_pass"`
	TotalFail       int     `json:"total_fail"`
	OverallPassRate float64 `json:"overall_pass_rate"`
	AllPassing      bool    `json:"all_passing"`
}

// RunSummary reads report files and produces a summary.
// Returns: 0 (all PASS), 1 (any non-PASS), 2 (error).
func RunSummary(files []string, format string) int {
	if len(files) == 0 {
		fmt.Fprintln(os.Stderr, "error: summary requires at least one report file")
		return 2
	}

	output := SummaryOutput{
		SummaryTimestamp: time.Now().UTC().Format(time.RFC3339),
		Reports:         make([]ReportSummary, 0, len(files)),
	}

	allPassing := true
	totalSteps := 0
	totalPass := 0
	totalFail := 0

	for _, filePath := range files {
		data, err := os.ReadFile(filePath)
		if err != nil {
			if os.IsNotExist(err) {
				fmt.Fprintf(os.Stderr, "error: summary file not found: %s\n", filePath)
			} else {
				fmt.Fprintf(os.Stderr, "error: summary file not found: %s\n", filePath)
			}
			return 2
		}

		var report InputReport
		if err := json.Unmarshal(data, &report); err != nil {
			fmt.Fprintf(os.Stderr, "error: invalid summary input: %s: %s\n", filePath, err.Error())
			return 2
		}

		// Validate required fields
		if report.ManifestName == "" {
			fmt.Fprintf(os.Stderr, "error: invalid summary input: %s: missing required field manifest_name\n", filePath)
			return 2
		}
		if report.OverallStatus == "" {
			fmt.Fprintf(os.Stderr, "error: invalid summary input: %s: missing required field overall_status\n", filePath)
			return 2
		}
		if report.Steps == nil {
			fmt.Fprintf(os.Stderr, "error: invalid summary input: %s: missing required field steps\n", filePath)
			return 2
		}

		stepCount := len(report.Steps)
		passCount := 0
		for _, step := range report.Steps {
			if step.Status == "PASS" {
				passCount++
			}
		}
		failCount := stepCount - passCount

		var passRate float64
		if stepCount == 0 {
			passRate = 1.0
		} else {
			passRate = float64(passCount) / float64(stepCount)
		}

		if report.OverallStatus != "PASS" {
			allPassing = false
		}

		rs := ReportSummary{
			File:            filePath,
			ManifestName:    report.ManifestName,
			ManifestVersion: report.ManifestVersion,
			OverallStatus:   report.OverallStatus,
			StepCount:       stepCount,
			PassCount:       passCount,
			FailCount:       failCount,
			PassRate:        passRate,
		}
		output.Reports = append(output.Reports, rs)

		totalSteps += stepCount
		totalPass += passCount
		totalFail += failCount
	}

	var overallPassRate float64
	if totalSteps == 0 {
		overallPassRate = 1.0
	} else {
		overallPassRate = float64(totalPass) / float64(totalSteps)
	}

	output.Aggregate = Aggregate{
		TotalReports:    len(files),
		TotalSteps:      totalSteps,
		TotalPass:       totalPass,
		TotalFail:       totalFail,
		OverallPassRate: overallPassRate,
		AllPassing:      allPassing,
	}

	switch format {
	case "json":
		data, _ := json.MarshalIndent(output, "", "  ")
		fmt.Println(string(data))
	case "text":
		printTextSummary(&output)
	default:
		fmt.Fprintf(os.Stderr, "error: unknown format: %s\n", format)
		return 2
	}

	if allPassing {
		return 0
	}
	return 1
}

func printTextSummary(output *SummaryOutput) {
	for _, r := range output.Reports {
		pctRate := r.PassRate * 100.0
		fmt.Printf("%s@%s  %s  %d/%d steps  (%.1f%%)\n",
			r.ManifestName,
			r.ManifestVersion,
			r.OverallStatus,
			r.PassCount,
			r.StepCount,
			pctRate)
	}
	fmt.Println("---")
	pctOverall := output.Aggregate.OverallPassRate * 100.0
	fmt.Printf("%d reports, %d total steps, %.1f%% pass rate\n",
		output.Aggregate.TotalReports,
		output.Aggregate.TotalSteps,
		pctOverall)
}
GOEOF

###############################################################################
# NEW: internal/trend/trend.go — Trend subcommand
###############################################################################
cat > internal/trend/trend.go << 'GOEOF'
package trend

import (
	"encoding/json"
	"fmt"
	"os"
	"sort"
	"time"
)

var statusRank = map[string]int{
	"PASS":    4,
	"FAIL":    3,
	"ERROR":   2,
	"TIMEOUT": 1,
	"SKIPPED": 0,
}

type InputReport struct {
	ManifestName    string      `json:"manifest_name"`
	ManifestVersion string      `json:"manifest_version"`
	OverallStatus   string      `json:"overall_status"`
	Steps           []InputStep `json:"steps"`
}

type InputStep struct {
	ID     string `json:"id"`
	Status string `json:"status"`
}

type TrendOutput struct {
	TrendTimestamp string         `json:"trend_timestamp"`
	ReportCount    int            `json:"report_count"`
	StepTrends     []StepTrend    `json:"step_trends"`
	Aggregate      TrendAggregate `json:"aggregate"`
}

type StepTrend struct {
	StepID         string    `json:"step_id"`
	Statuses       []*string `json:"statuses"`
	FirstSeenIndex int       `json:"first_seen_index"`
	LastSeenIndex  int       `json:"last_seen_index"`
	StatusChanges  int       `json:"status_changes"`
	Stability      float64   `json:"stability"`
	Classification string    `json:"classification"`
}

type TrendAggregate struct {
	TotalStepsTracked int     `json:"total_steps_tracked"`
	StableCount       int     `json:"stable_count"`
	FlakyCount        int     `json:"flaky_count"`
	DegradingCount    int     `json:"degrading_count"`
	ImprovingCount    int     `json:"improving_count"`
	OverallStability  float64 `json:"overall_stability"`
}

// RunTrend analyses step status trends across multiple reports.
// Returns: 0 (only stable/improving), 1 (flaky or degrading present), 2 (error).
func RunTrend(files []string, format string) int {
	if len(files) < 2 {
		fmt.Fprintln(os.Stderr, "error: trend requires at least two report files")
		return 2
	}

	reports := make([]InputReport, 0, len(files))
	for _, filePath := range files {
		data, err := os.ReadFile(filePath)
		if err != nil {
			fmt.Fprintf(os.Stderr, "error: trend file not found: %s\n", filePath)
			return 2
		}
		var report InputReport
		if err := json.Unmarshal(data, &report); err != nil {
			fmt.Fprintf(os.Stderr, "error: invalid trend input: %s: %s\n", filePath, err.Error())
			return 2
		}
		if report.ManifestName == "" {
			fmt.Fprintf(os.Stderr, "error: invalid trend input: %s: missing manifest_name\n", filePath)
			return 2
		}
		if report.OverallStatus == "" {
			fmt.Fprintf(os.Stderr, "error: invalid trend input: %s: missing overall_status\n", filePath)
			return 2
		}
		if report.Steps == nil {
			fmt.Fprintf(os.Stderr, "error: invalid trend input: %s: missing steps\n", filePath)
			return 2
		}
		reports = append(reports, report)
	}

	// Collect all unique step IDs
	stepIDs := make(map[string]bool)
	for _, r := range reports {
		for _, s := range r.Steps {
			stepIDs[s.ID] = true
		}
	}

	sortedIDs := make([]string, 0, len(stepIDs))
	for id := range stepIDs {
		sortedIDs = append(sortedIDs, id)
	}
	sort.Strings(sortedIDs)

	reportCount := len(reports)
	stepTrends := make([]StepTrend, 0, len(sortedIDs))

	for _, stepID := range sortedIDs {
		statuses := make([]*string, reportCount)
		for i, r := range reports {
			for _, s := range r.Steps {
				if s.ID == stepID {
					st := s.Status
					statuses[i] = &st
					break
				}
			}
		}

		// Find first/last seen
		firstSeen := -1
		lastSeen := -1
		appearances := 0
		for i, s := range statuses {
			if s != nil {
				if firstSeen == -1 {
					firstSeen = i
				}
				lastSeen = i
				appearances++
			}
		}

		// Count status changes between consecutive non-null
		statusChanges := 0
		var prevStatus *string
		for _, s := range statuses {
			if s != nil {
				if prevStatus != nil && *s != *prevStatus {
					statusChanges++
				}
				prevStatus = s
			}
		}

		// Stability
		var stability float64
		if appearances <= 1 {
			stability = 1.0
		} else {
			stability = 1.0 - float64(statusChanges)/float64(appearances-1)
		}

		// Classification
		var classification string
		if statusChanges == 0 {
			classification = "stable"
		} else if statusChanges >= 2 {
			classification = "flaky"
		} else {
			// statusChanges == 1
			firstNonNull := ""
			lastNonNull := ""
			for _, s := range statuses {
				if s != nil {
					if firstNonNull == "" {
						firstNonNull = *s
					}
					lastNonNull = *s
				}
			}
			firstRank := statusRank[firstNonNull]
			lastRank := statusRank[lastNonNull]
			if lastRank < firstRank {
				classification = "degrading"
			} else {
				classification = "improving"
			}
		}

		stepTrends = append(stepTrends, StepTrend{
			StepID:         stepID,
			Statuses:       statuses,
			FirstSeenIndex: firstSeen,
			LastSeenIndex:  lastSeen,
			StatusChanges:  statusChanges,
			Stability:      stability,
			Classification: classification,
		})
	}

	// Aggregate
	agg := TrendAggregate{
		TotalStepsTracked: len(stepTrends),
	}
	totalStability := 0.0
	for _, st := range stepTrends {
		switch st.Classification {
		case "stable":
			agg.StableCount++
		case "flaky":
			agg.FlakyCount++
		case "degrading":
			agg.DegradingCount++
		case "improving":
			agg.ImprovingCount++
		}
		totalStability += st.Stability
	}
	if agg.TotalStepsTracked > 0 {
		agg.OverallStability = totalStability / float64(agg.TotalStepsTracked)
	} else {
		agg.OverallStability = 1.0
	}

	output := TrendOutput{
		TrendTimestamp: time.Now().UTC().Format(time.RFC3339),
		ReportCount:    reportCount,
		StepTrends:     stepTrends,
		Aggregate:      agg,
	}

	switch format {
	case "json":
		data, _ := json.MarshalIndent(output, "", "  ")
		fmt.Println(string(data))
	case "text":
		printTextTrend(&output)
	default:
		fmt.Fprintf(os.Stderr, "error: unknown format: %s\n", format)
		return 2
	}

	if agg.DegradingCount > 0 || agg.FlakyCount > 0 {
		return 1
	}
	return 0
}

func printTextTrend(output *TrendOutput) {
	fmt.Printf("Trend Analysis (%d reports)\n", output.ReportCount)
	fmt.Println("==========================")
	for _, st := range output.StepTrends {
		statParts := make([]string, len(st.Statuses))
		for i, s := range st.Statuses {
			if s != nil {
				statParts[i] = *s
			} else {
				statParts[i] = "-"
			}
		}
		statusStr := ""
		for i, p := range statParts {
			if i > 0 {
				statusStr += ", "
			}
			statusStr += p
		}
		fmt.Printf("%s  %s  [%s]  stability=%.2f\n", st.StepID, st.Classification, statusStr, st.Stability)
	}
	fmt.Println("---")
	fmt.Printf("%d steps: %d stable, %d flaky, %d degrading, %d improving\n",
		output.Aggregate.TotalStepsTracked,
		output.Aggregate.StableCount,
		output.Aggregate.FlakyCount,
		output.Aggregate.DegradingCount,
		output.Aggregate.ImprovingCount)
	fmt.Printf("Overall stability: %.1f%%\n", output.Aggregate.OverallStability*100.0)
}
GOEOF

###############################################################################
# Update cmd/repro-verify/main.go — Add "trend" case and runTrend function
#
# Also ensures:
# - Policy does NOT modify overall_status (already correct from Round 2,
#   but we enforce it by keeping the same structure)
# - Exit code uses policy_overall_status when policy is present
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
	"repro-verify/internal/summary"
	"repro-verify/internal/trend"
	"repro-verify/internal/verify"
)

func main() {
	if len(os.Args) < 2 {
		fmt.Fprintln(os.Stderr, "usage: repro-verify <verify|fingerprint|graph|diff|summary|trend> [args]")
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
	case "summary":
		runSummary(os.Args[2:])
	case "trend":
		runTrend(os.Args[2:])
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

	// NOTE: report.Generate sets overall_status based on strict v1 verification
	// rules (raw status). The policy engine MUST NOT modify overall_status.
	// It only affects: (1) the policy_evaluation section, (2) the exit code.

	// If policy is defined, evaluate it and attach to report
	var policyEval *policy.PolicyEvaluation
	if m.Policy != nil {
		policyEval = policy.Evaluate(m, rep)
		// Serialize policy evaluation and attach as RawMessage
		evalData, _ := json.Marshal(policyEval)
		rawMsg := json.RawMessage(evalData)
		rep.PolicyEvaluation = rawMsg
		// overall_status is NOT modified here — it stays as the raw v1 result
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

func runSummary(args []string) {
	format := "json"
	var files []string
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--format":
			i++
			if i < len(args) {
				format = args[i]
			}
		default:
			files = append(files, args[i])
		}
		i++
	}
	exitCode := summary.RunSummary(files, format)
	os.Exit(exitCode)
}

func runTrend(args []string) {
	format := "json"
	var files []string
	i := 0
	for i < len(args) {
		switch args[i] {
		case "--format":
			i++
			if i < len(args) {
				format = args[i]
			}
		default:
			files = append(files, args[i])
		}
		i++
	}
	exitCode := trend.RunTrend(files, format)
	os.Exit(exitCode)
}

func init() {
	_ = engine.Execute // ensure import
}
GOEOF

###############################################################################
# Build the tool
###############################################################################
cd /app && go build -o /app/repro-verify ./cmd/repro-verify
