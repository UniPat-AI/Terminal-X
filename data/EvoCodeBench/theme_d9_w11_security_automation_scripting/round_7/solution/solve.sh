#!/bin/bash
set -e
cd /app

# 1. Fix timeline.go escalation_index: use abs(delta) instead of positive-only
python3 -c "
with open('timeline.go') as f:
    code = f.read()

# Replace 'if delta > 0 { sumPos += delta }' with 'if delta < 0 { delta = -delta }; sumPos += delta'
old = 'if delta > 0 { sumPos += delta }'
new = 'if delta < 0 { delta = -delta }\n\t\t\t\tsumPos += delta'
code = code.replace(old, new)
with open('timeline.go', 'w') as f:
    f.write(code)
"

# 2. Create aggregate.go
cat > aggregate.go << 'GOEOF'
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"os"
	"sort"
	"strings"
)

func cmdAggregate() {
	type snapshotInput struct {
		TotalThreats      int                `json:"total_threats"`
		ActiveCampaigns   int                `json:"active_campaigns"`
		MeanEnrichedRisk  float64            `json:"mean_enriched_risk"`
		DominantType      string             `json:"dominant_threat_type"`
		ActorThreatCounts map[string]float64 `json:"actor_threat_counts"`
	}

	var snapshots []snapshotInput
	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 1024*1024), 1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" { continue }
		var s snapshotInput
		if err := json.Unmarshal([]byte(line), &s); err != nil {
			fmt.Fprintf(os.Stderr, "Error: malformed JSON input: %v\n", err)
			os.Exit(2)
		}
		snapshots = append(snapshots, s)
	}

	n := len(snapshots)
	if n == 0 {
		empty := map[string]interface{}{
			"snapshot_count": 0, "total_threats": 0, "total_campaigns": 0,
			"global_mean_risk": 0.0, "global_max_mean_risk": 0.0,
			"global_risk_category": "low", "combined_actor_counts": map[string]int{},
			"top_actor": "", "dominant_threat_type": "", "type_counts": map[string]int{},
		}
		b, _ := json.Marshal(empty)
		fmt.Println(string(b))
		return
	}

	totalThreats := 0
	totalCampaigns := 0
	var weightedSum float64
	maxMean := 0.0
	combinedActors := make(map[string]int)
	domTypeCounts := make(map[string]int)
	typeCounts := make(map[string]int)

	for _, s := range snapshots {
		totalThreats += s.TotalThreats
		totalCampaigns += s.ActiveCampaigns
		weightedSum += s.MeanEnrichedRisk * float64(s.TotalThreats)
		if s.MeanEnrichedRisk > maxMean { maxMean = s.MeanEnrichedRisk }
		for a, c := range s.ActorThreatCounts {
			combinedActors[a] += int(c)
		}
		if s.DominantType != "" {
			domTypeCounts[s.DominantType]++
			typeCounts[s.DominantType] += s.TotalThreats
		}
	}

	globalMean := 0.0
	if totalThreats > 0 { globalMean = weightedSum / float64(totalThreats) }

	var riskCat string
	if globalMean < 100 { riskCat = "low" } else if globalMean < 250 { riskCat = "medium" } else if globalMean < 500 { riskCat = "high" } else { riskCat = "critical" }

	topActor := ""
	topActorCount := 0
	var actorKeys []string
	for a := range combinedActors { actorKeys = append(actorKeys, a) }
	sort.Strings(actorKeys)
	for _, a := range actorKeys {
		c := combinedActors[a]
		if c > topActorCount || (c == topActorCount && (topActor == "" || a < topActor)) {
			topActorCount = c
			topActor = a
		}
	}

	domType := ""
	domTypeMax := 0
	var dtKeys []string
	for t := range domTypeCounts { dtKeys = append(dtKeys, t) }
	sort.Strings(dtKeys)
	for _, t := range dtKeys {
		c := domTypeCounts[t]
		if c > domTypeMax || (c == domTypeMax && (domType == "" || t < domType)) {
			domTypeMax = c
			domType = t
		}
	}

	caJSON := make(map[string]int)
	for a, c := range combinedActors { caJSON[a] = c }
	if len(caJSON) == 0 { caJSON = map[string]int{} }

	tcJSON := make(map[string]int)
	for t, c := range typeCounts { tcJSON[t] = c }
	if len(tcJSON) == 0 { tcJSON = map[string]int{} }

	result := map[string]interface{}{
		"snapshot_count":       n,
		"total_threats":        totalThreats,
		"total_campaigns":      totalCampaigns,
		"global_mean_risk":     globalMean,
		"global_max_mean_risk": maxMean,
		"global_risk_category": riskCat,
		"combined_actor_counts": caJSON,
		"top_actor":            topActor,
		"dominant_threat_type":  domType,
		"type_counts":          tcJSON,
	}
	b, _ := json.Marshal(result)
	fmt.Println(string(b))
}
GOEOF

# 3. Register aggregate subcommand
sed -i '/case "alert"/a\	case "aggregate": cmdAggregate()' main.go

go build -o secsentinel .
