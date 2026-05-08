#!/bin/bash
set -e
cd /app

cat > anomaly.go << 'GOEOF'
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"sort"
	"strings"
)

func cmdAnomaly() {
	window := 5
	threshold := 2.0

	for i := 2; i < len(os.Args); i++ {
		switch os.Args[i] {
		case "--window":
			i++
			fmt.Sscanf(os.Args[i], "%d", &window)
		case "--threshold":
			i++
			fmt.Sscanf(os.Args[i], "%f", &threshold)
		}
	}

	if window < 2 {
		fmt.Fprintf(os.Stderr, "Error: --window must be >= 2\n")
		os.Exit(1)
	}

	type aggSnapshot struct {
		GlobalMeanRisk float64 `json:"global_mean_risk"`
		TotalThreats   int     `json:"total_threats"`
	}

	var snaps []aggSnapshot
	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 1024*1024), 1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		var s aggSnapshot
		if err := json.Unmarshal([]byte(line), &s); err != nil {
			fmt.Fprintf(os.Stderr, "Error: malformed JSON input: %v\n", err)
			os.Exit(2)
		}
		snaps = append(snaps, s)
	}

	if len(snaps) < 3 {
		fmt.Fprintf(os.Stderr, "Error: anomaly detection requires at least 3 snapshots\n")
		os.Exit(1)
	}

	round4 := func(v float64) float64 {
		return math.Round(v*10000) / 10000
	}

	popMeanStddev := func(vals []float64) (float64, float64) {
		n := float64(len(vals))
		sum := 0.0
		for _, v := range vals {
			sum += v
		}
		mean := sum / n
		variance := 0.0
		for _, v := range vals {
			d := v - mean
			variance += d * d
		}
		variance /= n
		return mean, math.Sqrt(variance)
	}

	computeZ := func(current, mean, stddev float64) float64 {
		if stddev == 0 {
			if current == mean {
				return 0.0
			} else if current > mean {
				return 999.0
			} else {
				return -999.0
			}
		}
		return (current - mean) / stddev
	}

	type metricDetail struct {
		Value        interface{} `json:"value"`
		BaselineMean float64     `json:"baseline_mean"`
		BaselineStd  float64     `json:"baseline_stddev"`
		ZScore       float64     `json:"z_score"`
	}

	type anomalyRecord struct {
		Index         int                     `json:"index"`
		Metrics       map[string]metricDetail `json:"metrics"`
		CombinedZ     float64                 `json:"combined_z"`
		BaselineCount int                     `json:"baseline_count"`
		Direction     string                  `json:"direction"`
		Severity      string                  `json:"severity"`
	}

	var results []anomalyRecord

	for i := 0; i < len(snaps); i++ {
		baseStart := i - window
		if baseStart < 0 {
			baseStart = 0
		}
		baseEnd := i
		baselineCount := baseEnd - baseStart
		if baselineCount < 2 {
			continue
		}

		var riskVals, threatVals []float64
		for j := baseStart; j < baseEnd; j++ {
			riskVals = append(riskVals, snaps[j].GlobalMeanRisk)
			threatVals = append(threatVals, float64(snaps[j].TotalThreats))
		}

		riskMean, riskStd := popMeanStddev(riskVals)
		threatMean, threatStd := popMeanStddev(threatVals)

		currentRisk := snaps[i].GlobalMeanRisk
		currentThreats := float64(snaps[i].TotalThreats)

		zRisk := computeZ(currentRisk, riskMean, riskStd)
		zThreats := computeZ(currentThreats, threatMean, threatStd)

		combinedZ := math.Sqrt(zRisk*zRisk + zThreats*zThreats)

		if combinedZ >= threshold {
			var direction string
			if zRisk >= 0 && zThreats >= 0 {
				direction = "above"
			} else if zRisk <= 0 && zThreats <= 0 {
				direction = "below"
			} else {
				direction = "mixed"
			}

			var severity string
			roundedCombined := round4(combinedZ)
			if roundedCombined >= 4.0 {
				severity = "extreme"
			} else if roundedCombined >= 3.0 {
				severity = "high"
			} else {
				severity = "moderate"
			}

			results = append(results, anomalyRecord{
				Index: i,
				Metrics: map[string]metricDetail{
					"global_mean_risk": {
						Value:        currentRisk,
						BaselineMean: round4(riskMean),
						BaselineStd:  round4(riskStd),
						ZScore:       round4(zRisk),
					},
					"total_threats": {
						Value:        snaps[i].TotalThreats,
						BaselineMean: round4(threatMean),
						BaselineStd:  round4(threatStd),
						ZScore:       round4(zThreats),
					},
				},
				CombinedZ:     round4(combinedZ),
				BaselineCount: baselineCount,
				Direction:     direction,
				Severity:      severity,
			})
		}
	}

	sort.SliceStable(results, func(i, j int) bool {
		if results[i].CombinedZ != results[j].CombinedZ {
			return results[i].CombinedZ > results[j].CombinedZ
		}
		return results[i].Index < results[j].Index
	})

	for _, r := range results {
		b, _ := json.Marshal(r)
		fmt.Println(string(b))
	}
}
GOEOF

# Register anomaly subcommand
sed -i '/case "track"/a\	case "anomaly": cmdAnomaly()' main.go

go build -o secsentinel .
