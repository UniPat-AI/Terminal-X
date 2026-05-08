#!/bin/bash
set -e
cd /app

# Correction: Fix prioritize label boundaries
sed -i 's/score >= 0.75/score >= 0.80/' prioritize.go
sed -i 's/score >= 0.50/score >= 0.55/' prioritize.go
sed -i 's/score >= 0.25/score >= 0.30/' prioritize.go

# Extension: Create forecast.go
cat > forecast.go << 'GOEOF'
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"strings"
)

func cmdForecast() {
	steps := 3

	for i := 2; i < len(os.Args); i++ {
		if os.Args[i] == "--steps" && i+1 < len(os.Args) {
			i++
			fmt.Sscanf(os.Args[i], "%d", &steps)
		}
	}

	if steps < 1 {
		fmt.Fprintf(os.Stderr, "Error: --steps must be >= 1\n")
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
		fmt.Fprintf(os.Stderr, "Error: forecast requires at least 3 snapshots\n")
		os.Exit(1)
	}

	round4 := func(v float64) float64 {
		return math.Round(v*10000) / 10000
	}

	n := float64(len(snaps))

	olsRegress := func(vals []float64) (float64, float64) {
		var sumX, sumY, sumXY, sumX2 float64
		for i, v := range vals {
			x := float64(i)
			sumX += x
			sumY += v
			sumXY += x * v
			sumX2 += x * x
		}
		denom := n*sumX2 - sumX*sumX
		if denom == 0 {
			return 0, sumY / n
		}
		slope := (n*sumXY - sumX*sumY) / denom
		intercept := (sumY - slope*sumX) / n
		return slope, intercept
	}

	meanOf := func(vals []float64) float64 {
		sum := 0.0
		for _, v := range vals {
			sum += v
		}
		return sum / float64(len(vals))
	}

	var riskVals, threatVals []float64
	for _, s := range snaps {
		riskVals = append(riskVals, s.GlobalMeanRisk)
		threatVals = append(threatVals, float64(s.TotalThreats))
	}

	riskSlope, riskIntercept := olsRegress(riskVals)
	threatSlope, threatIntercept := olsRegress(threatVals)

	riskMean := meanOf(riskVals)
	threatMean := meanOf(threatVals)

	predict := func(slope, intercept float64, startIdx int, count int) []float64 {
		preds := make([]float64, count)
		for i := 0; i < count; i++ {
			preds[i] = round4(slope*float64(startIdx+i) + intercept)
		}
		return preds
	}

	riskPreds := predict(riskSlope, riskIntercept, len(snaps), steps)
	threatPreds := predict(threatSlope, threatIntercept, len(snaps), steps)

	trendOf := func(slope float64) string {
		rs := round4(slope)
		if rs > 0 {
			return "increasing"
		} else if rs < 0 {
			return "decreasing"
		}
		return "stable"
	}

	riskTrend := trendOf(riskSlope)
	threatTrend := trendOf(threatSlope)

	var overallTrend string
	if (riskTrend == "increasing" && threatTrend == "decreasing") || (riskTrend == "decreasing" && threatTrend == "increasing") {
		overallTrend = "mixed"
	} else if riskTrend == "increasing" || threatTrend == "increasing" {
		overallTrend = "increasing"
	} else if riskTrend == "decreasing" || threatTrend == "decreasing" {
		overallTrend = "decreasing"
	} else {
		overallTrend = "stable"
	}

	maxRatio := 0.0
	if riskSlope > 0 {
		denom := math.Max(riskMean, 1.0)
		r := riskSlope / denom
		if r > maxRatio {
			maxRatio = r
		}
	}
	if threatSlope > 0 {
		denom := math.Max(threatMean, 1.0)
		r := threatSlope / denom
		if r > maxRatio {
			maxRatio = r
		}
	}

	var alertLevel string
	if maxRatio >= 0.5 {
		alertLevel = "critical"
	} else if maxRatio >= 0.2 {
		alertLevel = "warning"
	} else {
		alertLevel = "normal"
	}

	type metricOutput struct {
		Slope       float64     `json:"slope"`
		Intercept   float64     `json:"intercept"`
		Trend       string      `json:"trend"`
		LastValue   interface{} `json:"last_value"`
		Predictions []float64   `json:"predictions"`
	}

	type output struct {
		InputCount   int                     `json:"input_count"`
		Metrics      map[string]metricOutput `json:"metrics"`
		OverallTrend string                  `json:"overall_trend"`
		AlertLevel   string                  `json:"alert_level"`
	}

	result := output{
		InputCount: len(snaps),
		Metrics: map[string]metricOutput{
			"global_mean_risk": {
				Slope:       round4(riskSlope),
				Intercept:   round4(riskIntercept),
				Trend:       riskTrend,
				LastValue:   snaps[len(snaps)-1].GlobalMeanRisk,
				Predictions: riskPreds,
			},
			"total_threats": {
				Slope:       round4(threatSlope),
				Intercept:   round4(threatIntercept),
				Trend:       threatTrend,
				LastValue:   snaps[len(snaps)-1].TotalThreats,
				Predictions: threatPreds,
			},
		},
		OverallTrend: overallTrend,
		AlertLevel:   alertLevel,
	}

	b, _ := json.Marshal(result)
	fmt.Println(string(b))
}
GOEOF

# Register forecast subcommand
sed -i '/case "anomaly"/a\	case "forecast": cmdForecast()' main.go

go build -o secsentinel .
