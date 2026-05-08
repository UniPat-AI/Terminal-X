#!/bin/bash
set -e
cd /app

# Create diff.go
cat > diff.go << 'GOEOF'
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"os"
	"sort"
	"strings"
)

func cmdDiff() {
	type aggregateInput struct {
		TotalThreats      int                `json:"total_threats"`
		TotalCampaigns    int                `json:"total_campaigns"`
		GlobalMeanRisk    float64            `json:"global_mean_risk"`
		GlobalRiskCat     string             `json:"global_risk_category"`
		CombinedActors    map[string]float64 `json:"combined_actor_counts"`
		TypeCounts        map[string]float64 `json:"type_counts"`
	}

	var snaps []aggregateInput
	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 1024*1024), 1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		var s aggregateInput
		if err := json.Unmarshal([]byte(line), &s); err != nil {
			fmt.Fprintf(os.Stderr, "Error: malformed JSON input: %v\n", err)
			os.Exit(2)
		}
		if s.CombinedActors == nil {
			s.CombinedActors = make(map[string]float64)
		}
		if s.TypeCounts == nil {
			s.TypeCounts = make(map[string]float64)
		}
		snaps = append(snaps, s)
	}

	if len(snaps) < 2 {
		fmt.Fprintf(os.Stderr, "Error: diff requires exactly 2 aggregate JSON lines\n")
		os.Exit(1)
	}

	baseline := snaps[0]
	current := snaps[1]

	catRank := map[string]int{"low": 0, "medium": 1, "high": 2, "critical": 3}

	threatDelta := current.TotalThreats - baseline.TotalThreats
	var threatPct float64
	if baseline.TotalThreats == 0 {
		if threatDelta > 0 {
			threatPct = 100.0
		} else if threatDelta < 0 {
			threatPct = -100.0
		} else {
			threatPct = 0.0
		}
	} else {
		threatPct = float64(threatDelta) / float64(baseline.TotalThreats) * 100.0
	}

	riskDelta := current.GlobalMeanRisk - baseline.GlobalMeanRisk
	var riskPct float64
	if baseline.GlobalMeanRisk == 0 {
		if riskDelta > 0 {
			riskPct = 100.0
		} else if riskDelta < 0 {
			riskPct = -100.0
		} else {
			riskPct = 0.0
		}
	} else {
		riskPct = riskDelta / baseline.GlobalMeanRisk * 100.0
	}

	var riskTrend string
	if riskDelta > 0 {
		riskTrend = "increasing"
	} else if riskDelta < 0 {
		riskTrend = "decreasing"
	} else {
		riskTrend = "stable"
	}

	var newActors, goneActors, persistActors []string
	actorDeltas := make(map[string]int)

	allActors := make(map[string]bool)
	for a := range baseline.CombinedActors {
		allActors[a] = true
	}
	for a := range current.CombinedActors {
		allActors[a] = true
	}
	for a := range allActors {
		bc := int(baseline.CombinedActors[a])
		cc := int(current.CombinedActors[a])
		actorDeltas[a] = cc - bc
		_, inBase := baseline.CombinedActors[a]
		_, inCurr := current.CombinedActors[a]
		if inBase && inCurr {
			persistActors = append(persistActors, a)
		} else if inCurr && !inBase {
			newActors = append(newActors, a)
		} else if inBase && !inCurr {
			goneActors = append(goneActors, a)
		}
	}
	sort.Strings(newActors)
	sort.Strings(goneActors)
	sort.Strings(persistActors)
	if newActors == nil {
		newActors = []string{}
	}
	if goneActors == nil {
		goneActors = []string{}
	}
	if persistActors == nil {
		persistActors = []string{}
	}

	typeShift := make(map[string]int)
	allTypes := make(map[string]bool)
	for t := range baseline.TypeCounts {
		allTypes[t] = true
	}
	for t := range current.TypeCounts {
		allTypes[t] = true
	}
	for t := range allTypes {
		bc := int(baseline.TypeCounts[t])
		cc := int(current.TypeCounts[t])
		typeShift[t] = cc - bc
	}

	campaignDelta := current.TotalCampaigns - baseline.TotalCampaigns

	escalation := catRank[current.GlobalRiskCat] > catRank[baseline.GlobalRiskCat]

	result := map[string]interface{}{
		"threat_count_delta":      threatDelta,
		"threat_count_pct_change": threatPct,
		"risk_delta":              riskDelta,
		"risk_pct_change":         riskPct,
		"risk_trend":              riskTrend,
		"new_actors":              newActors,
		"gone_actors":             goneActors,
		"persistent_actors":       persistActors,
		"actor_count_deltas":      actorDeltas,
		"type_shift":              typeShift,
		"campaign_delta":          campaignDelta,
		"risk_category_change":    map[string]string{"from": baseline.GlobalRiskCat, "to": current.GlobalRiskCat},
		"escalation":              escalation,
	}
	b, _ := json.Marshal(result)
	fmt.Println(string(b))
}
GOEOF

# Register diff subcommand
sed -i '/case "prioritize"/a\	case "diff": cmdDiff()' main.go

go build -o secsentinel .
