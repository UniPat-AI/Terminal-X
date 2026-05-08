#!/bin/bash
set -e
cd /app

cat > timeline.go << 'GOEOF'
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"sort"
	"strconv"
	"strings"
	"time"
)

func cmdTimeline() {
	args := os.Args[2:]
	var bucketMinStr, topNStr string
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--bucket-minutes":
			if i+1 < len(args) { bucketMinStr = args[i+1]; i++ }
		case "--top-n":
			if i+1 < len(args) { topNStr = args[i+1]; i++ }
		}
	}
	if bucketMinStr == "" {
		fmt.Fprintln(os.Stderr, "Error: --bucket-minutes is required")
		os.Exit(1)
	}
	bucketMin, err := strconv.Atoi(bucketMinStr)
	if err != nil || bucketMin <= 0 {
		fmt.Fprintln(os.Stderr, "Error: --bucket-minutes must be a positive integer")
		os.Exit(1)
	}
	topN := 3
	if topNStr != "" {
		if v, err := strconv.Atoi(topNStr); err == nil && v > 0 { topN = v }
	}
	bucketSec := int64(bucketMin) * 60

	type tlThreat struct {
		data    map[string]interface{}
		refTime time.Time
		ttype   string
		ers     float64
		sRank   int
		actors  []string
		iocSev  string
	}

	var threats []tlThreat
	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 1024*1024), 1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" { continue }
		var t map[string]interface{}
		if err := json.Unmarshal([]byte(line), &t); err != nil {
			fmt.Fprintf(os.Stderr, "Error: malformed JSON input: %v\n", err)
			os.Exit(2)
		}
		tt := getStringField(t, "threat_type")
		var refStr string
		if tt == "privilege_escalation" {
			refStr = getStringField(t, "timestamp")
		} else {
			refStr = getStringField(t, "first_seen")
		}
		refTime := parseTS(refStr)
		ers, _ := t["enriched_risk_score"].(float64)
		iocSev := getStringField(t, "ioc_severity")
		var actors []string
		if ta, ok := t["threat_actors"]; ok {
			if arr, ok := ta.([]interface{}); ok {
				for _, a := range arr {
					if s, ok := a.(string); ok { actors = append(actors, s) }
				}
			}
		}
		threats = append(threats, tlThreat{
			data: t, refTime: refTime, ttype: tt, ers: ers,
			sRank: sevRank(iocSev), actors: actors, iocSev: iocSev,
		})
	}

	buckets := make(map[int64][]int)
	for i, t := range threats {
		unix := t.refTime.Unix()
		bStart := (unix / bucketSec) * bucketSec
		buckets[bStart] = append(buckets[bStart], i)
	}

	var keys []int64
	for k := range buckets { keys = append(keys, k) }
	sort.Slice(keys, func(i, j int) bool { return keys[i] < keys[j] })

	for _, bk := range keys {
		indices := buckets[bk]
		n := len(indices)
		bStart := time.Unix(bk, 0).UTC()
		bEnd := time.Unix(bk+bucketSec, 0).UTC()

		var sumRisk, maxRisk, minRisk float64
		typeCount := make(map[string]int)
		actorSet := make(map[string]bool)
		sevHist := map[string]int{"none": 0, "low": 0, "medium": 0, "high": 0, "critical": 0}
		for j, idx := range indices {
			t := threats[idx]
			sumRisk += t.ers
			if j == 0 || t.ers > maxRisk { maxRisk = t.ers }
			if j == 0 || t.ers < minRisk { minRisk = t.ers }
			typeCount[t.ttype]++
			for _, a := range t.actors { actorSet[a] = true }
			sevHist[t.iocSev]++
		}
		avgRisk := sumRisk / float64(n)

		var variance float64
		for _, idx := range indices {
			d := threats[idx].ers - avgRisk
			variance += d * d
		}
		variance /= float64(n)
		stdDev := 0.0
		if n > 1 { stdDev = math.Sqrt(variance) }

		maxTC := 0
		var domType string
		for t, c := range typeCount {
			if c > maxTC || (c == maxTC && (domType == "" || t < domType)) {
				maxTC = c
				domType = t
			}
		}

		var uActors []string
		for a := range actorSet { uActors = append(uActors, a) }
		sort.Strings(uActors)
		if uActors == nil { uActors = []string{} }

		sorted := make([]int, len(indices))
		copy(sorted, indices)
		sort.Slice(sorted, func(a, b int) bool {
			ta, tb := threats[sorted[a]], threats[sorted[b]]
			if !ta.refTime.Equal(tb.refTime) { return ta.refTime.Before(tb.refTime) }
			return ta.ttype < tb.ttype
		})

		escIdx := 0.0
		if n >= 2 {
			sumPos := 0
			for k := 0; k < len(sorted)-1; k++ {
				delta := threats[sorted[k+1]].sRank - threats[sorted[k]].sRank
				if delta > 0 { sumPos += delta }
			}
			escIdx = float64(sumPos) / float64(4*(n-1))
		}

		// risk_trend: OLS slope of ers vs time offset in minutes from bucket_start
		riskTrend := 0.0
		if n >= 2 {
			bStartUnix := float64(bk)
			var tOffsets []float64
			for _, idx := range indices {
				tMin := (float64(threats[idx].refTime.Unix()) - bStartUnix) / 60.0
				tOffsets = append(tOffsets, tMin)
			}
			var tSum, eSum float64
			for j, idx := range indices {
				tSum += tOffsets[j]
				eSum += threats[idx].ers
			}
			tMean := tSum / float64(n)
			eMean := eSum / float64(n)
			var num, den float64
			for j, idx := range indices {
				dt := tOffsets[j] - tMean
				de := threats[idx].ers - eMean
				num += dt * de
				den += dt * dt
			}
			if den != 0 {
				riskTrend = num / den
			}
		}

		// burst_score: temporal clustering density
		burstScore := 0.0
		if n >= 2 {
			var pairSum float64
			for a := 0; a < len(indices); a++ {
				for b := a + 1; b < len(indices); b++ {
					diffSec := math.Abs(threats[indices[a]].refTime.Sub(threats[indices[b]].refTime).Seconds())
					diffMin := diffSec / 60.0
					pairSum += 1.0 / (1.0 + diffMin)
				}
			}
			nPairs := float64(n) * float64(n-1) / 2.0
			burstScore = pairSum / nPairs
		}

		topSorted := make([]int, len(indices))
		copy(topSorted, indices)
		sort.Slice(topSorted, func(a, b int) bool {
			ta, tb := threats[topSorted[a]], threats[topSorted[b]]
			if ta.ers != tb.ers { return ta.ers > tb.ers }
			if !ta.refTime.Equal(tb.refTime) { return ta.refTime.Before(tb.refTime) }
			return ta.ttype < tb.ttype
		})
		lim := topN
		if lim > len(topSorted) { lim = len(topSorted) }
		var topT []interface{}
		for _, idx := range topSorted[:lim] { topT = append(topT, threats[idx].data) }
		if topT == nil { topT = []interface{}{} }

		result := map[string]interface{}{
			"bucket_start":       bStart.Format(time.RFC3339),
			"bucket_end":         bEnd.Format(time.RFC3339),
			"threat_count":       n,
			"avg_risk":           avgRisk,
			"max_risk":           maxRisk,
			"min_risk":           minRisk,
			"risk_std_dev":       stdDev,
			"dominant_type":      domType,
			"type_distribution":  typeCount,
			"unique_actors":      uActors,
			"severity_histogram": sevHist,
			"escalation_index":   escIdx,
			"risk_trend":         riskTrend,
			"burst_score":        burstScore,
			"top_threats":        topT,
		}
		b, _ := json.Marshal(result)
		fmt.Println(string(b))
	}
}
GOEOF

sed -i '/case "correlate"/a\	case "timeline": cmdTimeline()' main.go

go build -o secsentinel .
