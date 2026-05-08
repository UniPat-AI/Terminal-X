#!/bin/bash
set -e
cd /app

# Create prioritize.go
cat > prioritize.go << 'GOEOF'
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"sort"
	"strings"
	"time"
)

func cmdPrioritize() {
	refTimeStr := ""
	for i := 2; i < len(os.Args); i++ {
		if os.Args[i] == "--reference-time" && i+1 < len(os.Args) {
			i++
			refTimeStr = os.Args[i]
		}
	}
	if refTimeStr == "" {
		fmt.Fprintf(os.Stderr, "Error: --reference-time is required\n")
		os.Exit(1)
	}
	refTime, err := time.Parse(time.RFC3339, refTimeStr)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: invalid reference-time format: %v\n", err)
		os.Exit(1)
	}

	sevRank := map[string]int{"none": 0, "low": 1, "medium": 2, "high": 3, "critical": 4}

	type threatEvent struct {
		ThreatType       string        `json:"threat_type"`
		SourceIP         string        `json:"source_ip"`
		FirstSeen        string        `json:"first_seen"`
		LastSeen         string        `json:"last_seen"`
		Timestamp        string        `json:"timestamp"`
		RiskScore        float64       `json:"risk_score"`
		EnrichedRisk     float64       `json:"enriched_risk_score"`
		ThreatActors     []string      `json:"threat_actors"`
		IOCSeverity      string        `json:"ioc_severity"`
		MaxIOCConfidence float64       `json:"max_ioc_confidence"`
		IOCMatches       []interface{} `json:"ioc_matches"`
	}

	type outputEvent struct {
		SourceIP      string             `json:"source_ip"`
		ThreatType    string             `json:"threat_type"`
		PriorityScore float64            `json:"priority_score"`
		PriorityLabel string             `json:"priority_label"`
		Components    map[string]float64 `json:"components"`
		EnrichedRisk  float64            `json:"enriched_risk_score"`
		IOCSeverity   string             `json:"ioc_severity"`
		ThreatActors  []string           `json:"threat_actors"`
		ReferenceTime string             `json:"reference_time"`
	}

	var results []outputEvent
	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 1024*1024), 1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" {
			continue
		}
		var e threatEvent
		if err := json.Unmarshal([]byte(line), &e); err != nil {
			fmt.Fprintf(os.Stderr, "Error: malformed JSON input: %v\n", err)
			os.Exit(2)
		}

		eventTimeStr := e.FirstSeen
		if e.ThreatType == "privilege_escalation" && e.Timestamp != "" {
			eventTimeStr = e.Timestamp
		}
		eventTime, _ := time.Parse(time.RFC3339, eventTimeStr)

		ageMinutes := refTime.Sub(eventTime).Minutes()
		if ageMinutes < 0 {
			ageMinutes = 0
		}

		sevComp := float64(sevRank[e.IOCSeverity]) / 4.0
		recComp := math.Pow(2, -ageMinutes/60.0)
		riskComp := e.EnrichedRisk / 500.0
		if riskComp > 1.0 {
			riskComp = 1.0
		}
		confComp := e.MaxIOCConfidence
		actorComp := float64(len(e.ThreatActors)) / 3.0
		if actorComp > 1.0 {
			actorComp = 1.0
		}

		score := 0.30*sevComp + 0.25*recComp + 0.25*riskComp + 0.15*confComp + 0.05*actorComp

		var label string
		if score >= 0.75 {
			label = "critical"
		} else if score >= 0.50 {
			label = "high"
		} else if score >= 0.25 {
			label = "medium"
		} else {
			label = "low"
		}

		results = append(results, outputEvent{
			SourceIP:      e.SourceIP,
			ThreatType:    e.ThreatType,
			PriorityScore: score,
			PriorityLabel: label,
			Components: map[string]float64{
				"severity":   sevComp,
				"recency":    recComp,
				"risk":       riskComp,
				"confidence": confComp,
				"actor":      actorComp,
			},
			EnrichedRisk:  e.EnrichedRisk,
			IOCSeverity:   e.IOCSeverity,
			ThreatActors:  e.ThreatActors,
			ReferenceTime: eventTimeStr,
		})
	}

	sort.SliceStable(results, func(i, j int) bool {
		if results[i].PriorityScore != results[j].PriorityScore {
			return results[i].PriorityScore > results[j].PriorityScore
		}
		return results[i].SourceIP < results[j].SourceIP
	})

	for _, r := range results {
		if r.ThreatActors == nil {
			r.ThreatActors = []string{}
		}
		b, _ := json.Marshal(r)
		fmt.Println(string(b))
	}
}
GOEOF

# Register prioritize subcommand
sed -i '/case "aggregate"/a\	case "prioritize": cmdPrioritize()' main.go

go build -o secsentinel .
