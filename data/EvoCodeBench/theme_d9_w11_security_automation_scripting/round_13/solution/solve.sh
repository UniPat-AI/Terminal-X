#!/bin/bash
set -e
cd /app

cat > histogram.go << 'GOEOF'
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

func cmdHistogram() {
	buckets := 5
	minVal := 0.0
	maxVal := 500.0

	for i := 2; i < len(os.Args); i++ {
		switch os.Args[i] {
		case "--buckets":
			i++
			fmt.Sscanf(os.Args[i], "%d", &buckets)
		case "--min":
			i++
			fmt.Sscanf(os.Args[i], "%f", &minVal)
		case "--max":
			i++
			fmt.Sscanf(os.Args[i], "%f", &maxVal)
		}
	}

	if buckets < 2 {
		fmt.Fprintf(os.Stderr, "Error: --buckets must be >= 2\n")
		os.Exit(1)
	}
	if minVal >= maxVal {
		fmt.Fprintf(os.Stderr, "Error: --min must be less than --max\n")
		os.Exit(1)
	}

	type event struct {
		EnrichedRisk float64 `json:"enriched_risk_score"`
	}

	var values []float64
	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 1024*1024), 1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		var e event
		if err := json.Unmarshal([]byte(line), &e); err != nil {
			fmt.Fprintf(os.Stderr, "Error: malformed JSON input: %v\n", err)
			os.Exit(2)
		}
		values = append(values, e.EnrichedRisk)
	}

	if len(values) == 0 {
		fmt.Fprintf(os.Stderr, "Error: no valid events provided\n")
		os.Exit(1)
	}

	round4 := func(v float64) float64 {
		return math.Round(v*10000) / 10000
	}

	bucketWidth := (maxVal - minVal) / float64(buckets)

	counts := make([]int, buckets)
	for _, v := range values {
		if v > maxVal {
			counts[buckets-1]++
		} else if v < minVal {
			counts[0]++
		} else {
			idx := int((v - minVal) / bucketWidth)
			if idx >= buckets {
				idx = buckets - 1
			}
			counts[idx]++
		}
	}

	type bucketOut struct {
		RangeStart float64 `json:"range_start"`
		RangeEnd   float64 `json:"range_end"`
		Count      int     `json:"count"`
		Percentage float64 `json:"percentage"`
	}

	n := float64(len(values))
	bucketResults := make([]bucketOut, buckets)
	for i := 0; i < buckets; i++ {
		bucketResults[i] = bucketOut{
			RangeStart: round4(minVal + float64(i)*bucketWidth),
			RangeEnd:   round4(minVal + float64(i+1)*bucketWidth),
			Count:      counts[i],
			Percentage: round4(float64(counts[i]) / n * 100),
		}
	}

	sorted := make([]float64, len(values))
	copy(sorted, values)
	sort.Float64s(sorted)

	percentile := func(p float64) float64 {
		if len(sorted) == 1 {
			return sorted[0]
		}
		rank := p / 100.0 * float64(len(sorted)-1)
		lower := int(math.Floor(rank))
		upper := int(math.Ceil(rank))
		frac := rank - float64(lower)
		return sorted[lower] + frac*(sorted[upper]-sorted[lower])
	}

	sum := 0.0
	for _, v := range values {
		sum += v
	}
	mean := sum / n

	variance := 0.0
	for _, v := range values {
		d := v - mean
		variance += d * d
	}
	variance /= n

	type statsOut struct {
		Min    float64 `json:"min"`
		Max    float64 `json:"max"`
		Mean   float64 `json:"mean"`
		Median float64 `json:"median"`
		P90    float64 `json:"p90"`
		P95    float64 `json:"p95"`
		Stddev float64 `json:"stddev"`
	}

	type output struct {
		EventCount  int         `json:"event_count"`
		BucketWidth float64     `json:"bucket_width"`
		Buckets     []bucketOut `json:"buckets"`
		Statistics  statsOut    `json:"statistics"`
	}

	result := output{
		EventCount:  len(values),
		BucketWidth: round4(bucketWidth),
		Buckets:     bucketResults,
		Statistics: statsOut{
			Min:    sorted[0],
			Max:    sorted[len(sorted)-1],
			Mean:   round4(mean),
			Median: round4(percentile(50)),
			P90:    round4(percentile(90)),
			P95:    round4(percentile(95)),
			Stddev: round4(math.Sqrt(variance)),
		},
	}

	b, _ := json.Marshal(result)
	fmt.Println(string(b))
}
GOEOF

# Register histogram subcommand
sed -i '/case "forecast"/a\	case "histogram": cmdHistogram()' main.go

go build -o secsentinel .
