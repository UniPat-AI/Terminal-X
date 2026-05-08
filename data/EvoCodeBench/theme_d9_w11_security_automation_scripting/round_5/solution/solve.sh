#!/bin/bash
set -e
cd /app

# 1. Fix timeline.go dominant_type tiebreak: highest avg ERS among tied types, then alphabetical
# Replace the dominant_type block
python3 -c "
import re
with open('timeline.go') as f:
    code = f.read()

old = '''maxTC := 0
\t\tvar domType string
\t\tfor t, c := range typeCount {
\t\t\tif c > maxTC || (c == maxTC && (domType == \"\" || t < domType)) {
\t\t\t\tmaxTC = c
\t\t\t\tdomType = t
\t\t\t}
\t\t}'''

new = '''maxTC := 0
\t\tvar domType string
\t\tdomERS := 0.0
\t\ttypeERSMap := make(map[string]float64)
\t\tfor _, idx := range indices {
\t\t\ttypeERSMap[threats[idx].ttype] += threats[idx].ers
\t\t}
\t\tfor t, c := range typeCount {
\t\t\tavgERS := typeERSMap[t] / float64(c)
\t\t\tif c > maxTC || (c == maxTC && avgERS > domERS) || (c == maxTC && avgERS == domERS && (domType == \"\" || t < domType)) {
\t\t\t\tmaxTC = c
\t\t\t\tdomType = t
\t\t\t\tdomERS = avgERS
\t\t\t}
\t\t}'''

code = code.replace(old, new)
with open('timeline.go', 'w') as f:
    f.write(code)
"

# 2. Create snapshot.go
cat > snapshot.go << 'GOEOF'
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

func cmdSnapshot() {
	args := os.Args[2:]
	campWindowStr := "60"
	bucketMinStr := "60"
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--campaign-window":
			if i+1 < len(args) { campWindowStr = args[i+1]; i++ }
		case "--bucket-minutes":
			if i+1 < len(args) { bucketMinStr = args[i+1]; i++ }
		}
	}
	campWindow, _ := strconv.Atoi(campWindowStr)
	if campWindow <= 0 { campWindow = 60 }
	bucketMin, _ := strconv.Atoi(bucketMinStr)
	if bucketMin <= 0 { bucketMin = 60 }
	bucketSec := int64(bucketMin) * 60

	type snapThreat struct {
		data     map[string]interface{}
		refTime  time.Time
		ttype    string
		ers      float64
		sourceIP string
		actors   map[string]bool
	}

	var threats []snapThreat
	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 1024*1024), 1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" { continue }
		var t map[string]interface{}
		if err := json.Unmarshal([]byte(line), &t); err != nil { continue }
		tt := getStringField(t, "threat_type")
		var refStr string
		if tt == "privilege_escalation" {
			refStr = getStringField(t, "timestamp")
		} else {
			refStr = getStringField(t, "first_seen")
		}
		refTime := parseTS(refStr)
		ers, _ := t["enriched_risk_score"].(float64)
		sourceIP := getStringField(t, "source_ip")
		actors := make(map[string]bool)
		if ta, ok := t["threat_actors"]; ok {
			if arr, ok := ta.([]interface{}); ok {
				for _, a := range arr {
					if s, ok := a.(string); ok { actors[s] = true }
				}
			}
		}
		threats = append(threats, snapThreat{
			data: t, refTime: refTime, ttype: tt, ers: ers,
			sourceIP: sourceIP, actors: actors,
		})
	}

	n := len(threats)
	if n == 0 {
		empty := map[string]interface{}{
			"total_threats": 0, "unique_sources": 0, "active_campaigns": 0,
			"max_campaign_size": 0, "risk_category": "low", "mean_enriched_risk": 0.0,
			"peak_bucket_avg": 0.0, "peak_bucket_start": "", "dominant_threat_type": "",
			"top_actor": "", "actor_threat_counts": map[string]int{},
		}
		b, _ := json.Marshal(empty)
		fmt.Println(string(b))
		return
	}

	srcSet := make(map[string]bool)
	for _, t := range threats { srcSet[t.sourceIP] = true }

	var sumERS float64
	for _, t := range threats { sumERS += t.ers }
	meanERS := sumERS / float64(n)

	var riskCat string
	if meanERS < 100 {
		riskCat = "low"
	} else if meanERS < 250 {
		riskCat = "medium"
	} else if meanERS < 500 {
		riskCat = "high"
	} else {
		riskCat = "critical"
	}

	typeCount := make(map[string]int)
	typeERS := make(map[string]float64)
	for _, t := range threats {
		typeCount[t.ttype]++
		typeERS[t.ttype] += t.ers
	}
	maxTC := 0
	var domType string
	domERS := 0.0
	for t, c := range typeCount {
		avgE := typeERS[t] / float64(c)
		if c > maxTC || (c == maxTC && avgE > domERS) || (c == maxTC && avgE == domERS && (domType == "" || t < domType)) {
			maxTC = c
			domType = t
			domERS = avgE
		}
	}

	actorCounts := make(map[string]int)
	for _, t := range threats {
		for a := range t.actors { actorCounts[a]++ }
	}
	topActor := ""
	topActorCount := 0
	for a, c := range actorCounts {
		if c > topActorCount || (c == topActorCount && (topActor == "" || a < topActor)) {
			topActorCount = c
			topActor = a
		}
	}

	parent := make([]int, n)
	ufRank := make([]int, n)
	for i := range parent { parent[i] = i }
	var find func(int) int
	find = func(x int) int {
		if parent[x] != x { parent[x] = find(parent[x]) }
		return parent[x]
	}
	ufUnion := func(a, b int) {
		ra, rb := find(a), find(b)
		if ra == rb { return }
		if ufRank[ra] < ufRank[rb] { ra, rb = rb, ra }
		parent[rb] = ra
		if ufRank[ra] == ufRank[rb] { ufRank[ra]++ }
	}
	timeWindow := float64(campWindow) * 60.0
	for i := 0; i < n; i++ {
		for j := i + 1; j < n; j++ {
			shared := false
			for a := range threats[i].actors {
				if threats[j].actors[a] { shared = true; break }
			}
			if !shared { continue }
			diff := math.Abs(threats[i].refTime.Sub(threats[j].refTime).Seconds())
			if diff <= timeWindow {
				ufUnion(i, j)
			}
		}
	}
	campSizes := make(map[int]int)
	for i := 0; i < n; i++ { campSizes[find(i)]++ }
	activeCampaigns := 0
	maxCampSize := 0
	for _, sz := range campSizes {
		if sz >= 2 {
			activeCampaigns++
			if sz > maxCampSize { maxCampSize = sz }
		}
	}

	buckets := make(map[int64][]int)
	for i, t := range threats {
		unix := t.refTime.Unix()
		bStart := (unix / bucketSec) * bucketSec
		buckets[bStart] = append(buckets[bStart], i)
	}
	peakAvg := 0.0
	var peakStart string
	var bkeys []int64
	for k := range buckets { bkeys = append(bkeys, k) }
	sort.Slice(bkeys, func(i, j int) bool { return bkeys[i] < bkeys[j] })
	for _, bk := range bkeys {
		indices := buckets[bk]
		var sum float64
		for _, idx := range indices { sum += threats[idx].ers }
		avg := sum / float64(len(indices))
		if peakStart == "" || avg > peakAvg {
			peakAvg = avg
			peakStart = time.Unix(bk, 0).UTC().Format(time.RFC3339)
		}
	}

	atcJSON := make(map[string]int)
	for a, c := range actorCounts { atcJSON[a] = c }

	result := map[string]interface{}{
		"total_threats":       n,
		"unique_sources":      len(srcSet),
		"active_campaigns":    activeCampaigns,
		"max_campaign_size":   maxCampSize,
		"risk_category":       riskCat,
		"mean_enriched_risk":  meanERS,
		"peak_bucket_avg":     peakAvg,
		"peak_bucket_start":   peakStart,
		"dominant_threat_type": domType,
		"top_actor":           topActor,
		"actor_threat_counts": atcJSON,
	}
	b, _ := json.Marshal(result)
	fmt.Println(string(b))
}
GOEOF

# 3. Register snapshot subcommand
sed -i '/case "timeline"/a\	case "snapshot": cmdSnapshot()' main.go

go build -o secsentinel .
