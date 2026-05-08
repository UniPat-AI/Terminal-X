#!/usr/bin/env bash
set -euo pipefail

cd /app

###############################################################################
# CORRECTED: internal/trend/trend.go — Fix overall_stability calculation
#
# The only change from R5/R6 is in the aggregate calculation:
# overall_stability now averages ONLY steps with appearances > 1.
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

// v5 corrected ranks: PASS=4, TIMEOUT=3, ERROR=2, FAIL=1, SKIPPED=0
var statusRank = map[string]int{
	"PASS":    4,
	"TIMEOUT": 3,
	"ERROR":   2,
	"FAIL":    1,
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

	type stepInfo struct {
		trend       StepTrend
		appearances int
	}

	stepInfos := make([]stepInfo, 0, len(sortedIDs))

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

		var stability float64
		if appearances <= 1 {
			stability = 1.0
		} else {
			stability = 1.0 - float64(statusChanges)/float64(appearances-1)
		}

		var classification string
		if statusChanges == 0 {
			classification = "stable"
		} else if statusChanges >= 2 {
			classification = "flaky"
		} else {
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

		si := stepInfo{
			trend: StepTrend{
				StepID:         stepID,
				Statuses:       statuses,
				FirstSeenIndex: firstSeen,
				LastSeenIndex:  lastSeen,
				StatusChanges:  statusChanges,
				Stability:      stability,
				Classification: classification,
			},
			appearances: appearances,
		}
		stepInfos = append(stepInfos, si)
	}

	// Build step trends array and aggregate
	stepTrends := make([]StepTrend, 0, len(stepInfos))
	agg := TrendAggregate{TotalStepsTracked: len(stepInfos)}

	// v7 CORRECTION: only average stability for steps with appearances > 1
	multiAppStabilitySum := 0.0
	multiAppCount := 0

	for _, si := range stepInfos {
		stepTrends = append(stepTrends, si.trend)

		switch si.trend.Classification {
		case "stable":
			agg.StableCount++
		case "flaky":
			agg.FlakyCount++
		case "degrading":
			agg.DegradingCount++
		case "improving":
			agg.ImprovingCount++
		}

		if si.appearances > 1 {
			multiAppStabilitySum += si.trend.Stability
			multiAppCount++
		}
	}

	if multiAppCount > 0 {
		agg.OverallStability = multiAppStabilitySum / float64(multiAppCount)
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
		output.Aggregate.TotalStepsTracked, output.Aggregate.StableCount,
		output.Aggregate.FlakyCount, output.Aggregate.DegradingCount,
		output.Aggregate.ImprovingCount)
	fmt.Printf("Overall stability: %.1f%%\n", output.Aggregate.OverallStability*100.0)
}
GOEOF

###############################################################################
# Build the tool
###############################################################################
cd /app && go build -o /app/repro-verify ./cmd/repro-verify
