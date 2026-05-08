#!/bin/bash
set -e
cd /app

# === R7 Change 1: Modify compare.go to use importance-weighted composite scoring ===

# Use awk to transform compare.go:
# 1. Remove simple sum accumulation (sum := 0.0, sum += nv)
# 2. Remove old composite calculation
# 3. Set composite to 0 in struct literal (will be computed later)
# 4. Before the sort, insert importance-weighted computation

awk '
/sum := 0\.0/ { next }
/sum \+= nv/ { next }
/composite := sum \/ float64\(len\(sharedMetrics\)\)/ { next }
/composite:  composite,/ {
    sub(/composite:  composite,/, "composite:  0,")
    print
    next
}
/\/\/ Sort by composite score descending/ {
    print "\t// Compute importance weights (std of each metric'"'"'s normalized values)"
    print "\tmetricWeights := make(map[string]float64)"
    print "\ttotalWeight := 0.0"
    print "\tnExp := float64(len(normExps))"
    print "\tif nExp >= 2 {"
    print "\t\tfor _, m := range sharedMetrics {"
    print "\t\t\tmeanN := 0.0"
    print "\t\t\tfor _, e := range normExps {"
    print "\t\t\t\tmeanN += e.normalized[m]"
    print "\t\t\t}"
    print "\t\t\tmeanN /= nExp"
    print "\t\t\tsumSq := 0.0"
    print "\t\t\tfor _, e := range normExps {"
    print "\t\t\t\td := e.normalized[m] - meanN"
    print "\t\t\t\tsumSq += d * d"
    print "\t\t\t}"
    print "\t\t\tstdVal := math.Sqrt(sumSq / (nExp - 1))"
    print "\t\t\tmetricWeights[m] = stdVal"
    print "\t\t\ttotalWeight += stdVal"
    print "\t\t}"
    print "\t}"
    print "\tif totalWeight == 0 {"
    print "\t\tfor _, m := range sharedMetrics {"
    print "\t\t\tmetricWeights[m] = 1.0 / float64(len(sharedMetrics))"
    print "\t\t}"
    print "\t} else {"
    print "\t\tfor _, m := range sharedMetrics {"
    print "\t\t\tmetricWeights[m] /= totalWeight"
    print "\t\t}"
    print "\t}"
    print "\tfor i := range normExps {"
    print "\t\tcs := 0.0"
    print "\t\tfor _, m := range sharedMetrics {"
    print "\t\t\tcs += metricWeights[m] * normExps[i].normalized[m]"
    print "\t\t}"
    print "\t\tnormExps[i].composite = cs"
    print "\t}"
    print ""
    print $0
    next
}
{ print }
' compare.go > compare.go.tmp && mv compare.go.tmp compare.go

# === R7 Change 2: Add profile command to main.go ===
sed -i 's/case "status":/case "profile":\
		err = cmdProfile(args)\
	case "status":/' main.go

# === R7 Change 3: Create profile.go ===
cat > profile.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"sort"
)

type ProfileOutput struct {
	Pipeline             string                       `json:"pipeline"`
	TotalExperiments     int                          `json:"total_experiments"`
	CompletedExperiments int                          `json:"completed_experiments"`
	CriticalPath         CriticalPathInfo             `json:"critical_path"`
	StageProfiles        []StageProfile               `json:"stage_profiles"`
	ParameterSensitivity map[string]map[string]float64 `json:"parameter_sensitivity"`
	ParallelSpeedup      ParallelSpeedupInfo          `json:"parallel_speedup"`
}

type CriticalPathInfo struct {
	Stages              []string `json:"stages"`
	MeanDurationSeconds float64  `json:"mean_duration_seconds"`
	FractionOfTotal     float64  `json:"fraction_of_total"`
}

type StageProfile struct {
	Name                   string  `json:"name"`
	MeanDurationSeconds    float64 `json:"mean_duration_seconds"`
	StdDurationSeconds     float64 `json:"std_duration_seconds"`
	CoefficientOfVariation float64 `json:"coefficient_of_variation"`
	BottleneckScore        float64 `json:"bottleneck_score"`
	IsBottleneck           bool    `json:"is_bottleneck"`
}

type ParallelSpeedupInfo struct {
	SequentialMeanSeconds float64 `json:"sequential_mean_seconds"`
	ParallelMeanSeconds   float64 `json:"parallel_mean_seconds"`
	MaxSpeedup            float64 `json:"max_speedup"`
}

func cmdProfile(args []string) error {
	if len(args) < 1 {
		return fmt.Errorf("usage: mlpipe profile <pipeline.yaml>")
	}

	p, err := loadPipeline(args[0])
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

	// Build stage dependency map
	stageDeps := make(map[string][]string)
	for _, s := range p.Stages {
		stageDeps[s.Name] = s.DependsOn
	}

	// Get parameter names sorted
	paramNames := make([]string, 0, len(p.Parameters))
	for name := range p.Parameters {
		paramNames = append(paramNames, name)
	}
	sort.Strings(paramNames)

	// Get expected experiment IDs
	expIDs := expectedExperimentIDsSorted(p)
	stateDir := filepath.Join(".mlpipe", "state")

	totalExps := len(expIDs)
	completedCount := 0

	// stageDurations[stageName] = list of durations from completed experiments
	stageDurations := make(map[string][]float64)
	for _, sn := range stageOrder {
		stageDurations[sn] = []float64{}
	}

	// For parameter sensitivity: collect metric values per experiment
	type expMetricData struct {
		params  map[string]string
		metrics map[string]float64
	}
	var completedExpData []expMetricData

	for _, expID := range expIDs {
		expDir := filepath.Join(stateDir, expID)
		if _, err := os.Stat(expDir); err != nil {
			continue
		}

		// Check if experiment is completed (all stages completed or skipped)
		allDone := true
		stageDataMap := make(map[string]StageStatus)
		for _, sn := range stageOrder {
			statusFile := filepath.Join(expDir, sn+".json")
			data, readErr := os.ReadFile(statusFile)
			if readErr != nil {
				allDone = false
				break
			}
			var ss StageStatus
			if err := json.Unmarshal(data, &ss); err != nil {
				allDone = false
				break
			}
			if ss.Status != "completed" && ss.Status != "skipped" {
				allDone = false
				break
			}
			stageDataMap[sn] = ss
		}

		if !allDone {
			continue
		}

		completedCount++

		// Collect stage durations (rounded to 1dp before aggregation)
		for _, sn := range stageOrder {
			ss := stageDataMap[sn]
			dur := round1(parseDuration(ss))
			stageDurations[sn] = append(stageDurations[sn], dur)
		}

		// Collect metrics for sensitivity analysis
		metrics := make(map[string]float64)
		for _, sn := range stageOrder {
			ss := stageDataMap[sn]
			for _, m := range ss.Metrics {
				metrics[m.Name] = m.Value
			}
		}

		completedExpData = append(completedExpData, expMetricData{
			params:  parseExpParams(expID, paramNames),
			metrics: metrics,
		})
	}

	if completedCount == 0 {
		return fmt.Errorf("no completed experiments found")
	}

	// Compute stage mean durations
	stageMeans := make(map[string]float64)
	for _, sn := range stageOrder {
		durs := stageDurations[sn]
		if len(durs) == 0 {
			stageMeans[sn] = 0
		} else {
			sum := 0.0
			for _, d := range durs {
				sum += d
			}
			stageMeans[sn] = sum / float64(len(durs))
		}
	}

	// Build topo index for tie-breaking
	topoIdx := make(map[string]int)
	for i, sn := range stageOrder {
		topoIdx[sn] = i
	}

	// Critical path DP
	longestTo := make(map[string]float64)
	parent := make(map[string]string)

	for _, sn := range stageOrder {
		longestTo[sn] = stageMeans[sn]
		parent[sn] = ""

		deps := stageDeps[sn]
		if len(deps) > 0 {
			bestVal := -1.0
			bestDep := ""
			for _, dep := range deps {
				if longestTo[dep] > bestVal || (longestTo[dep] == bestVal && (bestDep == "" || topoIdx[dep] < topoIdx[bestDep])) {
					bestVal = longestTo[dep]
					bestDep = dep
				}
			}
			if bestDep != "" {
				longestTo[sn] = stageMeans[sn] + longestTo[bestDep]
				parent[sn] = bestDep
			}
		}
	}

	// Find stage with max longestTo (tie-break: first in topo order)
	maxLongest := -1.0
	criticalEnd := ""
	for _, sn := range stageOrder {
		if longestTo[sn] > maxLongest {
			maxLongest = longestTo[sn]
			criticalEnd = sn
		}
	}

	// Reconstruct critical path
	var critPath []string
	current := criticalEnd
	for current != "" {
		critPath = append([]string{current}, critPath...)
		current = parent[current]
	}

	// Sequential total
	seqTotal := 0.0
	for _, sn := range stageOrder {
		seqTotal += stageMeans[sn]
	}

	fraction := 0.0
	if seqTotal > 0 {
		fraction = maxLongest / seqTotal
	}

	// Stage profiles
	var stageProfiles []StageProfile
	for _, sn := range stageOrder {
		durs := stageDurations[sn]
		mean := stageMeans[sn]

		stdDev := 0.0
		if len(durs) > 1 {
			sumSq := 0.0
			for _, d := range durs {
				diff := d - mean
				sumSq += diff * diff
			}
			stdDev = math.Sqrt(sumSq / float64(len(durs)-1))
		}

		cv := 0.0
		if mean > 0 {
			cv = stdDev / mean
		}

		bs := 0.0
		if seqTotal > 0 {
			bs = mean / seqTotal
		}

		isBottleneck := bs > 1.0/float64(len(stageOrder))

		stageProfiles = append(stageProfiles, StageProfile{
			Name:                   sn,
			MeanDurationSeconds:    round1(mean),
			StdDurationSeconds:     math.Round(stdDev*10000) / 10000,
			CoefficientOfVariation: math.Round(cv*10000) / 10000,
			BottleneckScore:        math.Round(bs*10000) / 10000,
			IsBottleneck:           isBottleneck,
		})
	}

	// Parameter sensitivity (eta-squared)
	type metricDef struct {
		name      string
		objective string
	}
	var objMetrics []metricDef
	seen := make(map[string]bool)
	for _, stage := range p.Stages {
		for _, m := range stage.Metrics {
			if (m.Objective == "minimize" || m.Objective == "maximize") && !seen[m.Name] {
				objMetrics = append(objMetrics, metricDef{name: m.Name, objective: m.Objective})
				seen[m.Name] = true
			}
		}
	}
	sort.Slice(objMetrics, func(i, j int) bool {
		return objMetrics[i].name < objMetrics[j].name
	})

	sensitivity := make(map[string]map[string]float64)
	for _, pn := range paramNames {
		sensitivity[pn] = make(map[string]float64)
		for _, mi := range objMetrics {
			groups := make(map[string][]float64)
			for _, ed := range completedExpData {
				pv := ed.params[pn]
				if val, ok := ed.metrics[mi.name]; ok {
					groups[pv] = append(groups[pv], val)
				}
			}
			sensitivity[pn][mi.name] = math.Round(profileEtaSquared(groups)*10000) / 10000
		}
	}

	// Parallel speedup
	speedup := 1.0
	roundedSeq := round1(seqTotal)
	roundedPar := round1(maxLongest)
	if roundedPar > 0 && roundedSeq > 0 {
		speedup = roundedSeq / roundedPar
	}

	output := ProfileOutput{
		Pipeline:             p.Name,
		TotalExperiments:     totalExps,
		CompletedExperiments: completedCount,
		CriticalPath: CriticalPathInfo{
			Stages:              critPath,
			MeanDurationSeconds: round1(maxLongest),
			FractionOfTotal:     math.Round(fraction*10000) / 10000,
		},
		StageProfiles:        stageProfiles,
		ParameterSensitivity: sensitivity,
		ParallelSpeedup: ParallelSpeedupInfo{
			SequentialMeanSeconds: round1(seqTotal),
			ParallelMeanSeconds:   round1(maxLongest),
			MaxSpeedup:            math.Round(speedup*10000) / 10000,
		},
	}

	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	return enc.Encode(output)
}

func profileEtaSquared(groups map[string][]float64) float64 {
	var allVals []float64
	nGroups := 0
	for _, vals := range groups {
		if len(vals) > 0 {
			nGroups++
			allVals = append(allVals, vals...)
		}
	}

	if nGroups < 2 || len(allVals) < 2 {
		return 0
	}

	grandMean := 0.0
	for _, v := range allVals {
		grandMean += v
	}
	grandMean /= float64(len(allVals))

	ssTotal := 0.0
	for _, v := range allVals {
		d := v - grandMean
		ssTotal += d * d
	}

	if ssTotal == 0 {
		return 0
	}

	ssBetween := 0.0
	for _, vals := range groups {
		if len(vals) == 0 {
			continue
		}
		groupMean := 0.0
		for _, v := range vals {
			groupMean += v
		}
		groupMean /= float64(len(vals))
		ssBetween += float64(len(vals)) * (groupMean - grandMean) * (groupMean - grandMean)
	}

	return ssBetween / ssTotal
}
GOEOF

go build -o mlpipe .
