#!/bin/bash
set -e
cd /app

# Correction: Adjust forecast alert thresholds
sed -i 's/if maxRatio >= 0.5 {/if maxRatio >= 0.4 {/' forecast.go
sed -i 's/} else if maxRatio >= 0.2 {/} else if maxRatio >= 0.15 {/' forecast.go

# Extension: Create rate.go
cat > rate.go << 'GOEOF'
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"strings"
)

func cmdRate() {
	minSnapshots := 2

	for i := 2; i < len(os.Args); i++ {
		switch os.Args[i] {
		case "--min-snapshots":
			i++
			fmt.Sscanf(os.Args[i], "%d", &minSnapshots)
		}
	}

	if minSnapshots < 2 {
		fmt.Fprintf(os.Stderr, "Error: --min-snapshots must be >= 2\n")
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

	if len(snaps) < minSnapshots {
		fmt.Fprintf(os.Stderr, "Error: need at least %d snapshots, got %d\n", minSnapshots, len(snaps))
		os.Exit(1)
	}

	round4 := func(v float64) float64 {
		return math.Round(v*10000) / 10000
	}

	n := len(snaps)
	stepCount := n - 1

	riskDeltas := make([]float64, stepCount)
	threatDeltas := make([]int, stepCount)

	for i := 0; i < stepCount; i++ {
		riskDeltas[i] = snaps[i+1].GlobalMeanRisk - snaps[i].GlobalMeanRisk
		threatDeltas[i] = snaps[i+1].TotalThreats - snaps[i].TotalThreats
	}

	meanFloat := func(vals []float64) float64 {
		sum := 0.0
		for _, v := range vals {
			sum += v
		}
		return sum / float64(len(vals))
	}

	popStddev := func(vals []float64) float64 {
		m := meanFloat(vals)
		sum := 0.0
		for _, v := range vals {
			d := v - m
			sum += d * d
		}
		return math.Sqrt(sum / float64(len(vals)))
	}

	maxAbsFloat := func(vals []float64) float64 {
		best := vals[0]
		for _, v := range vals[1:] {
			if math.Abs(v) > math.Abs(best) || (math.Abs(v) == math.Abs(best) && v > best) {
				best = v
			}
		}
		return best
	}

	minAbsFloat := func(vals []float64) float64 {
		best := vals[0]
		for _, v := range vals[1:] {
			if math.Abs(v) < math.Abs(best) || (math.Abs(v) == math.Abs(best) && v > best) {
				best = v
			}
		}
		return best
	}

	maxAbsInt := func(vals []int) int {
		best := vals[0]
		for _, v := range vals[1:] {
			av := v
			if av < 0 {
				av = -av
			}
			ab := best
			if ab < 0 {
				ab = -ab
			}
			if av > ab || (av == ab && v > best) {
				best = v
			}
		}
		return best
	}

	minAbsInt := func(vals []int) int {
		best := vals[0]
		for _, v := range vals[1:] {
			av := v
			if av < 0 {
				av = -av
			}
			ab := best
			if ab < 0 {
				ab = -ab
			}
			if av < ab || (av == ab && v > best) {
				best = v
			}
		}
		return best
	}

	riskMean := round4(meanFloat(riskDeltas))
	riskVol := round4(popStddev(riskDeltas))
	riskMax := maxAbsFloat(riskDeltas)
	riskMin := minAbsFloat(riskDeltas)

	threatDeltasFloat := make([]float64, stepCount)
	for i, v := range threatDeltas {
		threatDeltasFloat[i] = float64(v)
	}
	threatMean := round4(meanFloat(threatDeltasFloat))
	threatVol := round4(popStddev(threatDeltasFloat))
	threatMax := maxAbsInt(threatDeltas)
	threatMin := minAbsInt(threatDeltas)

	stabilityCheck := func(vol, meanRate float64) string {
		threshold := math.Abs(meanRate)
		if threshold < 1.0 {
			threshold = 1.0
		}
		if vol < 0.1*threshold {
			return "stable"
		}
		return "volatile"
	}

	riskStability := stabilityCheck(riskVol, riskMean)
	threatStability := stabilityCheck(threatVol, threatMean)

	overallStability := "stable"
	if riskStability == "volatile" || threatStability == "volatile" {
		overallStability = "volatile"
	}

	type riskMetricOut struct {
		MeanRate  float64   `json:"mean_rate"`
		MaxRate   float64   `json:"max_rate"`
		MinRate   float64   `json:"min_rate"`
		Volatility float64  `json:"volatility"`
		Stability string    `json:"stability"`
		Deltas    []float64 `json:"deltas"`
	}

	type threatMetricOut struct {
		MeanRate  float64 `json:"mean_rate"`
		MaxRate   int     `json:"max_rate"`
		MinRate   int     `json:"min_rate"`
		Volatility float64 `json:"volatility"`
		Stability string  `json:"stability"`
		Deltas    []int   `json:"deltas"`
	}

	type metricsOut struct {
		GlobalMeanRisk riskMetricOut   `json:"global_mean_risk"`
		TotalThreats   threatMetricOut `json:"total_threats"`
	}

	type output struct {
		InputCount       int        `json:"input_count"`
		StepCount        int        `json:"step_count"`
		Metrics          metricsOut `json:"metrics"`
		OverallStability string     `json:"overall_stability"`
	}

	result := output{
		InputCount: n,
		StepCount:  stepCount,
		Metrics: metricsOut{
			GlobalMeanRisk: riskMetricOut{
				MeanRate:  riskMean,
				MaxRate:   riskMax,
				MinRate:   riskMin,
				Volatility: riskVol,
				Stability: riskStability,
				Deltas:    riskDeltas,
			},
			TotalThreats: threatMetricOut{
				MeanRate:  threatMean,
				MaxRate:   threatMax,
				MinRate:   threatMin,
				Volatility: threatVol,
				Stability: threatStability,
				Deltas:    threatDeltas,
			},
		},
		OverallStability: overallStability,
	}

	b, _ := json.Marshal(result)
	fmt.Println(string(b))
}
GOEOF

# Register rate subcommand
sed -i '/case "compliance"/a\	case "rate": cmdRate()' main.go

go build -o secsentinel .
