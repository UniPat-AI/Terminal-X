#!/bin/bash
set -e
cd /app

# Round 4 runs on top of rounds 1-3 state. Only R4-specific changes needed.

# === R4 Change 1: Add new fields to Report struct ===
# Insert CompositeScores, NormalizedMetrics, MetricImportance, ScoreSensitivity after MetricRankings line
awk '{
  print $0
  if (index($0, "MetricRankings") > 0 && index($0, "metric_rankings") > 0) {
    print "\tCompositeScores   map[string]float64              `json:\"composite_scores\"`"
    print "\tNormalizedMetrics map[string]map[string]float64   `json:\"normalized_metrics\"`"
    print "\tMetricImportance  map[string]float64              `json:\"metric_importance\"`"
    print "\tScoreSensitivity  map[string]SensitivityEntry     `json:\"score_sensitivity\"`"
  }
}' report.go > report.go.tmp && mv report.go.tmp report.go

# === R4 Change 2: Replace findBestExperiment with computeCompositeScores ===
awk '{
  if (index($0, "bestExp := findBestExperiment(experiments, metricRankings)") > 0) {
    print "\tcompositeScores, normalizedMetrics, metricImportance, scoreSensitivity, bestExp := computeCompositeScores(experiments, objectives)"
  } else {
    print $0
  }
}' report.go > report.go.tmp && mv report.go.tmp report.go

# === R4 Change 3: Add new fields to Report initialization ===
awk '{
  if (index($0, "MetricRankings: metricRankings,") > 0) {
    print $0
    print "\t\tCompositeScores:   compositeScores,"
    print "\t\tNormalizedMetrics: normalizedMetrics,"
    print "\t\tMetricImportance:  metricImportance,"
    print "\t\tScoreSensitivity:  scoreSensitivity,"
  } else {
    print $0
  }
}' report.go > report.go.tmp && mv report.go.tmp report.go

# === R4 Change 4: Create composite.go ===
cat > composite.go << 'GOEOF'
package main

import (
	"math"
	"sort"
)

type SensitivityEntry struct {
	BestWithout  string  `json:"best_without"`
	MaxComposite float64 `json:"max_composite"`
}

func computeCompositeScores(experiments []ExperimentResult, objectives map[string]string) (map[string]float64, map[string]map[string]float64, map[string]float64, map[string]SensitivityEntry, string) {
	compositeScores := make(map[string]float64)
	normalizedMetrics := make(map[string]map[string]float64)
	metricImportance := make(map[string]float64)
	scoreSensitivity := make(map[string]SensitivityEntry)

	if len(experiments) == 0 {
		return compositeScores, normalizedMetrics, metricImportance, scoreSensitivity, ""
	}

	metricNames := make([]string, 0, len(objectives))
	for name := range objectives {
		metricNames = append(metricNames, name)
	}
	sort.Strings(metricNames)

	if len(metricNames) == 0 {
		bestID := experiments[0].ID
		for _, exp := range experiments {
			if exp.ID < bestID {
				bestID = exp.ID
			}
		}
		return compositeScores, normalizedMetrics, metricImportance, scoreSensitivity, bestID
	}

	type metricRange struct {
		min, max float64
	}
	ranges := make(map[string]metricRange)
	for _, name := range metricNames {
		first := true
		var mn, mx float64
		for _, exp := range experiments {
			if val, ok := exp.Metrics[name]; ok {
				if first {
					mn = val
					mx = val
					first = false
				} else {
					if val < mn {
						mn = val
					}
					if val > mx {
						mx = val
					}
				}
			}
		}
		ranges[name] = metricRange{min: mn, max: mx}
	}

	normalize := func(name string, val float64) float64 {
		r := ranges[name]
		if r.max == r.min {
			return 0.5
		}
		if objectives[name] == "maximize" {
			return (val - r.min) / (r.max - r.min)
		}
		return (r.max - val) / (r.max - r.min)
	}

	// Compute normalized values for each experiment and each metric
	perMetricNormalized := make(map[string][]float64)
	expRawNorm := make(map[string]map[string]float64)

	for _, exp := range experiments {
		normMap := make(map[string]float64)
		rawNorm := make(map[string]float64)
		sum := 0.0
		count := 0
		for _, name := range metricNames {
			val, ok := exp.Metrics[name]
			if !ok {
				continue
			}
			normalized := normalize(name, val)
			rounded := math.Round(normalized*10000) / 10000
			normMap[name] = rounded
			rawNorm[name] = normalized
			perMetricNormalized[name] = append(perMetricNormalized[name], normalized)
			sum += normalized
			count++
		}
		if count > 0 {
			compositeScores[exp.ID] = math.Round(sum/float64(count)*10000) / 10000
		}
		if len(normMap) > 0 {
			normalizedMetrics[exp.ID] = normMap
		}
		expRawNorm[exp.ID] = rawNorm
	}

	// Compute metric importance = sample std of normalized values
	for _, name := range metricNames {
		vals := perMetricNormalized[name]
		n := len(vals)
		if n <= 1 {
			metricImportance[name] = 0
			continue
		}
		mean := 0.0
		for _, v := range vals {
			mean += v
		}
		mean /= float64(n)
		varSum := 0.0
		for _, v := range vals {
			d := v - mean
			varSum += d * d
		}
		std := math.Sqrt(varSum / float64(n-1))
		metricImportance[name] = math.Round(std*10000) / 10000
	}

	// Find best experiment
	bestID := ""
	bestScore := -1.0
	for _, exp := range experiments {
		score, ok := compositeScores[exp.ID]
		if !ok {
			continue
		}
		if score > bestScore || (score == bestScore && exp.ID < bestID) {
			bestScore = score
			bestID = exp.ID
		}
	}

	// Score sensitivity: leave-one-metric-out analysis
	for skipIdx, skipName := range metricNames {
		if len(metricNames) == 1 {
			looBest := experiments[0].ID
			for _, exp := range experiments {
				if exp.ID < looBest {
					looBest = exp.ID
				}
			}
			scoreSensitivity[skipName] = SensitivityEntry{BestWithout: looBest, MaxComposite: 0}
			continue
		}
		looBest := ""
		looBestScore := -1.0
		for _, exp := range experiments {
			sum := 0.0
			count := 0
			for i, name := range metricNames {
				if i == skipIdx {
					continue
				}
				if norm, ok := expRawNorm[exp.ID][name]; ok {
					sum += norm
					count++
				}
			}
			if count > 0 {
				score := math.Round(sum/float64(count)*10000) / 10000
				if score > looBestScore || (score == looBestScore && exp.ID < looBest) {
					looBestScore = score
					looBest = exp.ID
				}
			}
		}
		scoreSensitivity[skipName] = SensitivityEntry{BestWithout: looBest, MaxComposite: looBestScore}
	}

	return compositeScores, normalizedMetrics, metricImportance, scoreSensitivity, bestID
}
GOEOF

go build -o mlpipe .
