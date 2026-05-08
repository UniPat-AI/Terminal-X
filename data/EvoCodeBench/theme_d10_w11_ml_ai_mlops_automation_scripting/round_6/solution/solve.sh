#!/bin/bash
set -e
cd /app

# Round 6 runs on top of rounds 1-5 state. Only R6-specific changes needed.

# === R6 Change 1: Create scope.go with helper functions ===
cat > scope.go << 'GOEOF'
package main

import "sort"

func expectedExperimentIDs(p *Pipeline) map[string]bool {
	combos := expandParameters(p.Parameters)
	ids := make(map[string]bool, len(combos))
	for _, combo := range combos {
		ids[experimentID(combo)] = true
	}
	return ids
}

func expectedExperimentIDsSorted(p *Pipeline) []string {
	combos := expandParameters(p.Parameters)
	ids := make([]string, 0, len(combos))
	seen := make(map[string]bool)
	for _, combo := range combos {
		id := experimentID(combo)
		if !seen[id] {
			ids = append(ids, id)
			seen[id] = true
		}
	}
	sort.Strings(ids)
	return ids
}
GOEOF

# === R6 Change 2: Patch report.go to scope experiments to pipeline parameter grid ===
# After R1+R3+R4, report.go has:
#   entries, err := os.ReadDir(stateDir)
#   if err != nil { return ... }
#   objectives := make(...)
#   ...objectives loop...
#   var experiments []ExperimentResult
#   allMetricValues := make(...)
#   for _, entry := range entries { ... }
#   sort.Slice(experiments, ...)
#
# State machine:
#   state 0: normal passthrough
#   state 1: entered after matching "entries, err := os.ReadDir(stateDir)" -- skip until "objectives :="
#   state 3: entered after matching "var experiments []ExperimentResult" -- skip until "sort.Slice(experiments"

awk '
BEGIN { state = 0 }
state == 0 && /entries, err := os\.ReadDir\(stateDir\)/ {
    print "\texpectedIDs := expectedExperimentIDs(p)"
    state = 1
    next
}
state == 1 {
    if (/objectives :=/) {
        state = 0
        print $0
    }
    next
}
state == 0 && /var experiments \[\]ExperimentResult/ {
    print "\tvar experiments []ExperimentResult"
    print "\tallMetricValues := make(map[string][]float64)"
    print ""
    print "\tfor expID := range expectedIDs {"
    print "\t\texpDir := filepath.Join(stateDir, expID)"
    print "\t\tstageFiles, err := os.ReadDir(expDir)"
    print "\t\tif err != nil {"
    print "\t\t\tcontinue"
    print "\t\t}"
    print "\t\tmetrics := make(map[string]float64)"
    print "\t\tfor _, sf := range stageFiles {"
    print "\t\t\tif filepath.Ext(sf.Name()) != \".json\" {"
    print "\t\t\t\tcontinue"
    print "\t\t\t}"
    print "\t\t\tdata, err := os.ReadFile(filepath.Join(expDir, sf.Name()))"
    print "\t\t\tif err != nil {"
    print "\t\t\t\tcontinue"
    print "\t\t\t}"
    print "\t\t\tvar status StageStatus"
    print "\t\t\tif err := json.Unmarshal(data, &status); err != nil {"
    print "\t\t\t\tcontinue"
    print "\t\t\t}"
    print "\t\t\tfor _, m := range status.Metrics {"
    print "\t\t\t\tmetrics[m.Name] = m.Value"
    print "\t\t\t\tallMetricValues[m.Name] = append(allMetricValues[m.Name], m.Value)"
    print "\t\t\t}"
    print "\t\t}"
    print "\t\texperiments = append(experiments, ExperimentResult{"
    print "\t\t\tID:      expID,"
    print "\t\t\tMetrics: metrics,"
    print "\t\t})"
    print "\t}"
    print ""
    print "\tif len(experiments) == 0 {"
    print "\t\treturn fmt.Errorf(\"no experiments found for this pipeline\")"
    print "\t}"
    state = 3
    next
}
state == 3 {
    if (/sort\.Slice\(experiments/) {
        state = 0
        print $0
    }
    next
}
{ print $0 }
' report.go > report.go.tmp && mv report.go.tmp report.go

# === R6 Change 3: Patch export.go to scope experiments to pipeline parameter grid ===
# After R5, export.go has:
#   stateDir := filepath.Join(".mlpipe", "state")
#   entries, err := os.ReadDir(stateDir)
#   if err != nil { ... }
#   var experiments []ExperimentResult
#   for _, entry := range entries { ... }
#   if len(experiments) == 0 { ... }
#
# State machine:
#   state 0: normal passthrough
#   state 1: entered after matching "entries, err := os.ReadDir(stateDir)" -- skip until "if len(experiments) == 0"

awk '
BEGIN { state = 0 }
state == 0 && /entries, err := os\.ReadDir\(stateDir\)/ {
    print "\texpectedIDs := expectedExperimentIDs(pipeline)"
    print ""
    print "\tvar experiments []ExperimentResult"
    print "\tfor expID := range expectedIDs {"
    print "\t\texpDir := filepath.Join(stateDir, expID)"
    print "\t\tfiles, err := os.ReadDir(expDir)"
    print "\t\tif err != nil {"
    print "\t\t\tcontinue"
    print "\t\t}"
    print "\t\tmetrics := make(map[string]float64)"
    print "\t\tfor _, f := range files {"
    print "\t\t\tif !strings.HasSuffix(f.Name(), \".json\") {"
    print "\t\t\t\tcontinue"
    print "\t\t\t}"
    print "\t\t\tdata, err := os.ReadFile(filepath.Join(expDir, f.Name()))"
    print "\t\t\tif err != nil {"
    print "\t\t\t\tcontinue"
    print "\t\t\t}"
    print "\t\t\tvar status StageStatus"
    print "\t\t\tif err := json.Unmarshal(data, &status); err != nil {"
    print "\t\t\t\tcontinue"
    print "\t\t\t}"
    print "\t\t\tfor _, m := range status.Metrics {"
    print "\t\t\t\tmetrics[m.Name] = m.Value"
    print "\t\t\t}"
    print "\t\t}"
    print "\t\tif len(metrics) > 0 {"
    print "\t\t\texperiments = append(experiments, ExperimentResult{"
    print "\t\t\t\tID:      expID,"
    print "\t\t\t\tMetrics: metrics,"
    print "\t\t\t})"
    print "\t\t}"
    print "\t}"
    state = 1
    next
}
state == 1 {
    if (/if len\(experiments\) == 0/) {
        state = 0
        print $0
    }
    next
}
{ print $0 }
' export.go > export.go.tmp && mv export.go.tmp export.go

# === R6 Change 4: Add status command to main.go ===
sed -i 's/case "export":/case "status":\
		err = cmdStatus(args)\
	case "export":/' main.go

# === R6 Change 5: Create status.go with full implementation ===
cat > status.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

type StatusOutput struct {
	Pipeline             string                        `json:"pipeline"`
	TotalExperiments     int                           `json:"total_experiments"`
	CompletedExperiments int                           `json:"completed_experiments"`
	FailedExperiments    int                           `json:"failed_experiments"`
	PendingExperiments   int                           `json:"pending_experiments"`
	Experiments          []ExperimentStatus            `json:"experiments"`
	StageSummary         map[string]StageSummaryEntry  `json:"stage_summary"`
	ParameterBreakdown   map[string]map[string]ParamValueStatus `json:"parameter_breakdown"`
	Health               HealthInfo                    `json:"health"`
}

type ExperimentStatus struct {
	ID                   string             `json:"id"`
	Status               string             `json:"status"`
	Stages               []StageInfo        `json:"stages"`
	CompletedStages      int                `json:"completed_stages"`
	TotalStages          int                `json:"total_stages"`
	TotalDurationSeconds float64            `json:"total_duration_seconds"`
	Parameters           map[string]string  `json:"parameters"`
}

type StageInfo struct {
	Name            string  `json:"name"`
	Status          string  `json:"status"`
	ExitCode        int     `json:"exit_code"`
	Retries         int     `json:"retries"`
	DurationSeconds float64 `json:"duration_seconds"`
}

type StageSummaryEntry struct {
	Completed          int     `json:"completed"`
	Failed             int     `json:"failed"`
	Skipped            int     `json:"skipped"`
	Pending            int     `json:"pending"`
	MeanDurationSeconds float64 `json:"mean_duration_seconds"`
	MaxDurationSeconds  float64 `json:"max_duration_seconds"`
}

type ParamValueStatus struct {
	Completed int `json:"completed"`
	Failed    int `json:"failed"`
	Pending   int `json:"pending"`
}

type HealthInfo struct {
	CompletionRate            float64  `json:"completion_rate"`
	FailureRate               float64  `json:"failure_rate"`
	MostFailedStage           *string  `json:"most_failed_stage"`
	SlowestStage              *string  `json:"slowest_stage"`
	EstimatedRemainingSeconds float64  `json:"estimated_remaining_seconds"`
}

func round1(v float64) float64 {
	return math.Round(v*10) / 10
}

func round4f(v float64) float64 {
	return math.Round(v*10000) / 10000
}

func parseDuration(ss StageStatus) float64 {
	if ss.StartTime == "" || ss.EndTime == "" {
		return 0
	}
	st, err1 := time.Parse(time.RFC3339, ss.StartTime)
	et, err2 := time.Parse(time.RFC3339, ss.EndTime)
	if err1 != nil || err2 != nil {
		return 0
	}
	d := et.Sub(st).Seconds()
	if d < 0 {
		return 0
	}
	return d
}

func cmdStatus(args []string) error {
	if len(args) < 1 {
		return fmt.Errorf("usage: mlpipe status <pipeline.yaml> [flags]")
	}

	pipelinePath := args[0]
	filterStatus := ""
	filterStage := ""

	for i := 1; i < len(args); i++ {
		switch args[i] {
		case "--filter-status":
			if i+1 >= len(args) {
				return fmt.Errorf("--filter-status requires a value")
			}
			i++
			filterStatus = args[i]
			if filterStatus != "completed" && filterStatus != "failed" && filterStatus != "pending" && filterStatus != "running" {
				return fmt.Errorf("invalid filter-status value: %s", filterStatus)
			}
		case "--stage":
			if i+1 >= len(args) {
				return fmt.Errorf("--stage requires a value")
			}
			i++
			filterStage = args[i]
		}
	}

	p, err := loadPipeline(pipelinePath)
	if err != nil {
		return err
	}
	if errs := validatePipeline(p); len(errs) > 0 {
		return fmt.Errorf("pipeline has validation errors")
	}

	groups, err := topologicalSort(p.Stages)
	if err != nil {
		return err
	}
	stageOrder := flattenGroups(groups)

	// Validate --stage flag
	if filterStage != "" {
		found := false
		for _, sn := range stageOrder {
			if sn == filterStage {
				found = true
				break
			}
		}
		if !found {
			return fmt.Errorf("stage %q not found in pipeline", filterStage)
		}
	}

	// Get parameter names sorted
	paramNames := make([]string, 0, len(p.Parameters))
	for name := range p.Parameters {
		paramNames = append(paramNames, name)
	}
	sort.Strings(paramNames)

	expIDs := expectedExperimentIDsSorted(p)
	stateDir := filepath.Join(".mlpipe", "state")

	// Stage summary accumulators
	type stageSummaryAcc struct {
		completed int
		failed    int
		skipped   int
		pending   int
		durations []float64
	}
	stageSumMap := make(map[string]*stageSummaryAcc)
	for _, sn := range stageOrder {
		stageSumMap[sn] = &stageSummaryAcc{}
	}

	// Parameter breakdown accumulators
	type paramValAcc struct {
		completed int
		failed    int
		pending   int
	}
	paramBreakdown := make(map[string]map[string]*paramValAcc)
	for _, pn := range paramNames {
		paramBreakdown[pn] = make(map[string]*paramValAcc)
	}

	var allExperiments []ExperimentStatus
	completedCount := 0
	failedCount := 0
	pendingCount := 0

	var completedTotalDurations []float64

	for _, expID := range expIDs {
		expDir := filepath.Join(stateDir, expID)
		expStatus := ExperimentStatus{
			ID:          expID,
			TotalStages: len(stageOrder),
			Parameters:  parseExpParams(expID, paramNames),
		}

		_, dirErr := os.Stat(expDir)
		hasStageFiles := false

		var stages []StageInfo
		completedStages := 0
		hasFailed := false
		hasRunning := false
		totalDuration := 0.0

		for _, stageName := range stageOrder {
			si := StageInfo{
				Name:            stageName,
				Status:          "pending",
				ExitCode:        -1,
				Retries:         0,
				DurationSeconds: 0,
			}

			if dirErr == nil {
				statusFile := filepath.Join(expDir, stageName+".json")
				data, readErr := os.ReadFile(statusFile)
				if readErr == nil {
					hasStageFiles = true
					var ss StageStatus
					if err := json.Unmarshal(data, &ss); err == nil {
						si.Status = ss.Status
						si.ExitCode = ss.ExitCode
						si.Retries = ss.Retries
						dur := parseDuration(ss)
						si.DurationSeconds = round1(dur)
					}
				}
			}

			totalDuration += si.DurationSeconds

			acc := stageSumMap[stageName]
			switch si.Status {
			case "completed":
				completedStages++
				acc.completed++
				acc.durations = append(acc.durations, si.DurationSeconds)
			case "failed":
				hasFailed = true
				acc.failed++
			case "skipped":
				acc.skipped++
			case "running":
				hasRunning = true
				acc.pending++
			case "pending":
				acc.pending++
			}

			stages = append(stages, si)
		}

		expStatus.Stages = stages
		expStatus.CompletedStages = completedStages
		expStatus.TotalDurationSeconds = round1(totalDuration)

		if dirErr != nil || !hasStageFiles {
			expStatus.Status = "pending"
			pendingCount++
		} else if hasFailed {
			expStatus.Status = "failed"
			failedCount++
		} else if hasRunning {
			expStatus.Status = "running"
		} else {
			allDone := true
			for _, s := range stages {
				if s.Status != "completed" && s.Status != "skipped" {
					allDone = false
					break
				}
			}
			if allDone {
				expStatus.Status = "completed"
				completedCount++
			} else {
				expStatus.Status = "pending"
				pendingCount++
			}
		}

		if expStatus.Status == "completed" {
			completedTotalDurations = append(completedTotalDurations, expStatus.TotalDurationSeconds)
		}

		// Parameter breakdown
		for _, pn := range paramNames {
			pv := expStatus.Parameters[pn]
			if paramBreakdown[pn][pv] == nil {
				paramBreakdown[pn][pv] = &paramValAcc{}
			}
			switch expStatus.Status {
			case "completed":
				paramBreakdown[pn][pv].completed++
			case "failed":
				paramBreakdown[pn][pv].failed++
			default:
				paramBreakdown[pn][pv].pending++
			}
		}

		allExperiments = append(allExperiments, expStatus)
	}

	// Build stage_summary
	orderedStageSummary := make(map[string]StageSummaryEntry, len(stageOrder))
	for _, sn := range stageOrder {
		acc := stageSumMap[sn]
		entry := StageSummaryEntry{
			Completed: acc.completed,
			Failed:    acc.failed,
			Skipped:   acc.skipped,
			Pending:   acc.pending,
		}
		if len(acc.durations) > 0 {
			sum := 0.0
			maxD := 0.0
			for _, d := range acc.durations {
				sum += d
				if d > maxD {
					maxD = d
				}
			}
			entry.MeanDurationSeconds = round1(sum / float64(len(acc.durations)))
			entry.MaxDurationSeconds = round1(maxD)
		}
		orderedStageSummary[sn] = entry
	}

	// Build parameter_breakdown output
	paramBreakdownOut := make(map[string]map[string]ParamValueStatus)
	for _, pn := range paramNames {
		pvMap := make(map[string]ParamValueStatus)
		// Collect and sort values
		vals := make([]string, 0, len(paramBreakdown[pn]))
		for v := range paramBreakdown[pn] {
			vals = append(vals, v)
		}
		sort.Strings(vals)
		for _, v := range vals {
			acc := paramBreakdown[pn][v]
			pvMap[v] = ParamValueStatus{
				Completed: acc.completed,
				Failed:    acc.failed,
				Pending:   acc.pending,
			}
		}
		paramBreakdownOut[pn] = pvMap
	}

	// Build health section
	totalExp := len(expIDs)
	health := HealthInfo{}
	if totalExp > 0 {
		health.CompletionRate = round4f(float64(completedCount) / float64(totalExp))
		health.FailureRate = round4f(float64(failedCount) / float64(totalExp))
	}

	// most_failed_stage: stage with most failures, tie-break by topological order
	maxFails := 0
	for _, sn := range stageOrder {
		if stageSumMap[sn].failed > maxFails {
			maxFails = stageSumMap[sn].failed
		}
	}
	if maxFails > 0 {
		for _, sn := range stageOrder {
			if stageSumMap[sn].failed == maxFails {
				s := sn
				health.MostFailedStage = &s
				break
			}
		}
	}

	// slowest_stage: stage with highest mean_duration_seconds, tie-break by topological order
	maxMeanDur := -1.0
	hasAnyCompleted := false
	for _, sn := range stageOrder {
		entry := orderedStageSummary[sn]
		if stageSumMap[sn].completed > 0 {
			hasAnyCompleted = true
			if entry.MeanDurationSeconds > maxMeanDur {
				maxMeanDur = entry.MeanDurationSeconds
			}
		}
	}
	if hasAnyCompleted {
		for _, sn := range stageOrder {
			entry := orderedStageSummary[sn]
			if stageSumMap[sn].completed > 0 && entry.MeanDurationSeconds == maxMeanDur {
				s := sn
				health.SlowestStage = &s
				break
			}
		}
	}

	// estimated_remaining_seconds
	if pendingCount > 0 && len(completedTotalDurations) > 0 {
		sum := 0.0
		for _, d := range completedTotalDurations {
			sum += d
		}
		meanDur := sum / float64(len(completedTotalDurations))
		health.EstimatedRemainingSeconds = round1(meanDur * float64(pendingCount))
	}

	// Apply --filter-status to experiments array only
	filteredExperiments := allExperiments
	if filterStatus != "" {
		filteredExperiments = nil
		for _, exp := range allExperiments {
			if exp.Status == filterStatus {
				filteredExperiments = append(filteredExperiments, exp)
			}
		}
	}

	// Apply --stage filter to stages array per experiment
	if filterStage != "" {
		for i := range filteredExperiments {
			var filtered []StageInfo
			for _, si := range filteredExperiments[i].Stages {
				if si.Name == filterStage {
					filtered = append(filtered, si)
				}
			}
			filteredExperiments[i].Stages = filtered
		}
	}

	// Handle nil experiments slice for JSON (should be [] not null)
	if filteredExperiments == nil {
		filteredExperiments = []ExperimentStatus{}
	}

	output := StatusOutput{
		Pipeline:             p.Name,
		TotalExperiments:     totalExp,
		CompletedExperiments: completedCount,
		FailedExperiments:    failedCount,
		PendingExperiments:   pendingCount,
		Experiments:          filteredExperiments,
		StageSummary:         orderedStageSummary,
		ParameterBreakdown:   paramBreakdownOut,
		Health:               health,
	}

	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	return enc.Encode(output)
}

// Ensure imports are used
var _ = strings.TrimSpace
var _ = time.Now
GOEOF

go build -o mlpipe .
