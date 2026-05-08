#!/bin/bash
set -e
cd /app

# === Fix 1: Change population std to sample std in report.go ===
# The computeStats function divides by len(values) (population std).
# It should divide by len(values)-1 (sample std / Bessel's correction).
# When len(values) <= 1, std should be 0.0.

awk '{
  if (index($0, "std := math.Sqrt(varSum / float64(len(values)))") > 0) {
    print "\tvar std float64"
    print "\tif len(values) <= 1 {"
    print "\t\tstd = 0.0"
    print "\t} else {"
    print "\t\tstd = math.Sqrt(varSum / float64(len(values)-1))"
    print "\t}"
  } else {
    print $0
  }
}' report.go > report.go.tmp && mv report.go.tmp report.go

# === Fix 2: Add sweep command to main.go ===
sed -i 's/case "compare":/case "sweep":\n\t\terr = cmdSweep(args)\n\tcase "compare":/' main.go

# === Fix 3: Create sweep.go ===
cat > sweep.go << 'GOEOF'
package main

import (
	"encoding/json"
	"fmt"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strings"
)

type SweepResult struct {
	Parameter  string       `json:"parameter"`
	Metric     string       `json:"metric"`
	Objective  string       `json:"objective"`
	Groups     []SweepGroup `json:"groups"`
	AnovaF     *float64     `json:"anova_f"`
	BestValue  string       `json:"best_value"`
	EffectSize *float64     `json:"effect_size"`
}

type SweepGroup struct {
	Value string  `json:"value"`
	Count int     `json:"count"`
	Mean  float64 `json:"mean"`
	Std   float64 `json:"std"`
	Min   float64 `json:"min"`
	Max   float64 `json:"max"`
}

func round4(v float64) float64 {
	return math.Round(v*10000) / 10000
}

func sampleStd(vals []float64) float64 {
	n := len(vals)
	if n <= 1 {
		return 0.0
	}
	mean := 0.0
	for _, v := range vals {
		mean += v
	}
	mean /= float64(n)
	sumSq := 0.0
	for _, v := range vals {
		d := v - mean
		sumSq += d * d
	}
	return math.Sqrt(sumSq / float64(n-1))
}

func cmdSweep(args []string) error {
	var pipelinePath, metricName, paramName string
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--metric":
			if i+1 < len(args) {
				metricName = args[i+1]
				i++
			}
		case "--param":
			if i+1 < len(args) {
				paramName = args[i+1]
				i++
			}
		default:
			if pipelinePath == "" {
				pipelinePath = args[i]
			}
		}
	}
	if pipelinePath == "" || metricName == "" || paramName == "" {
		return fmt.Errorf("usage: mlpipe sweep <pipeline.yaml> --metric <name> --param <name>")
	}

	p, err := loadPipeline(pipelinePath)
	if err != nil {
		return err
	}

	// Validate metric exists in pipeline stages (any objective)
	metricObjective := ""
	for _, stage := range p.Stages {
		for _, m := range stage.Metrics {
			if m.Name == metricName {
				metricObjective = m.Objective
			}
		}
	}
	if metricObjective == "" {
		return fmt.Errorf("metric %q not found in pipeline stages", metricName)
	}

	// Validate parameter exists
	if _, ok := p.Parameters[paramName]; !ok {
		return fmt.Errorf("parameter %q not found in pipeline", paramName)
	}

	// Get all experiment parameter combinations
	combos := expandParameters(p.Parameters)
	if len(combos) == 0 {
		combos = []map[string]interface{}{{}}
	}

	// Group experiments by parameter value
	type groupData struct {
		values []float64
	}
	groups := make(map[string]*groupData)

	for _, combo := range combos {
		eid := experimentID(combo)
		stateDir := filepath.Join(".mlpipe", "state", eid)
		if _, err := os.Stat(stateDir); err != nil {
			continue
		}

		paramVal := fmt.Sprintf("%v", combo[paramName])

		// Collect metrics from state files
		entries, err := os.ReadDir(stateDir)
		if err != nil {
			continue
		}
		metricVal := math.NaN()
		for _, entry := range entries {
			if !strings.HasSuffix(entry.Name(), ".json") {
				continue
			}
			data, err := os.ReadFile(filepath.Join(stateDir, entry.Name()))
			if err != nil {
				continue
			}
			var status StageStatus
			if err := json.Unmarshal(data, &status); err != nil {
				continue
			}
			for _, m := range status.Metrics {
				if m.Name == metricName {
					metricVal = m.Value
				}
			}
		}
		if math.IsNaN(metricVal) {
			continue
		}

		if groups[paramVal] == nil {
			groups[paramVal] = &groupData{}
		}
		groups[paramVal].values = append(groups[paramVal].values, metricVal)
	}

	if len(groups) == 0 {
		return fmt.Errorf("no experiments have metric %q", metricName)
	}

	// Sort group keys alphabetically (as strings)
	groupKeys := make([]string, 0, len(groups))
	for k := range groups {
		groupKeys = append(groupKeys, k)
	}
	sort.Strings(groupKeys)

	// Compute group statistics
	K := len(groupKeys)
	N := 0
	allVals := []float64{}
	sweepGroups := make([]SweepGroup, K)
	groupMeans := make([]float64, K)

	for i, k := range groupKeys {
		vals := groups[k].values
		n := len(vals)
		N += n
		allVals = append(allVals, vals...)

		mean := 0.0
		for _, v := range vals {
			mean += v
		}
		mean /= float64(n)
		groupMeans[i] = mean

		minV := vals[0]
		maxV := vals[0]
		for _, v := range vals {
			if v < minV {
				minV = v
			}
			if v > maxV {
				maxV = v
			}
		}

		sweepGroups[i] = SweepGroup{
			Value: k,
			Count: n,
			Mean:  round4(mean),
			Std:   round4(sampleStd(vals)),
			Min:   round4(minV),
			Max:   round4(maxV),
		}
	}

	// Grand mean
	grandMean := 0.0
	for _, v := range allVals {
		grandMean += v
	}
	grandMean /= float64(N)

	// ANOVA F-statistic
	var anovaF *float64
	var withinGroupVar float64
	canComputeAnova := K >= 2 && N > K

	if canComputeAnova {
		betweenSum := 0.0
		withinSum := 0.0
		for i, k := range groupKeys {
			vals := groups[k].values
			nk := len(vals)
			betweenSum += float64(nk) * (groupMeans[i] - grandMean) * (groupMeans[i] - grandMean)
			for _, v := range vals {
				d := v - groupMeans[i]
				withinSum += d * d
			}
		}
		betweenVar := betweenSum / float64(K-1)
		withinGroupVar = withinSum / float64(N-K)
		if withinGroupVar > 0 {
			f := round4(betweenVar / withinGroupVar)
			anovaF = &f
		}
	}

	// Best value: lowest mean for minimize, highest mean for maximize/report
	bestIdx := 0
	for i := 1; i < K; i++ {
		if metricObjective == "minimize" {
			if groupMeans[i] < groupMeans[bestIdx] || (groupMeans[i] == groupMeans[bestIdx] && groupKeys[i] < groupKeys[bestIdx]) {
				bestIdx = i
			}
		} else {
			if groupMeans[i] > groupMeans[bestIdx] || (groupMeans[i] == groupMeans[bestIdx] && groupKeys[i] < groupKeys[bestIdx]) {
				bestIdx = i
			}
		}
	}
	bestValue := groupKeys[bestIdx]

	// Effect size: (max_group_mean - min_group_mean) / pooled_std
	var effectSize *float64
	if canComputeAnova && withinGroupVar > 0 {
		pooledStd := math.Sqrt(withinGroupVar)
		maxMean := groupMeans[0]
		minMean := groupMeans[0]
		for _, m := range groupMeans {
			if m > maxMean {
				maxMean = m
			}
			if m < minMean {
				minMean = m
			}
		}
		es := round4((maxMean - minMean) / pooledStd)
		effectSize = &es
	}

	result := SweepResult{
		Parameter:  paramName,
		Metric:     metricName,
		Objective:  metricObjective,
		Groups:     sweepGroups,
		AnovaF:     anovaF,
		BestValue:  bestValue,
		EffectSize: effectSize,
	}

	enc := json.NewEncoder(os.Stdout)
	enc.SetIndent("", "  ")
	return enc.Encode(result)
}
GOEOF

go build -o mlpipe .
