#!/bin/bash
set -e
cd /app

# Conflict: Change prioritize recency half-life from 60 to 30 minutes
sed -i 's|ageMinutes/60.0|ageMinutes/30.0|' prioritize.go

# Extension: Create track.go
cat > track.go << 'GOEOF'
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"os"
	"sort"
	"strings"
)

func cmdTrack() {
	type threatEvent struct {
		SourceIP     string   `json:"source_ip"`
		ThreatType   string   `json:"threat_type"`
		FirstSeen    string   `json:"first_seen"`
		LastSeen     string   `json:"last_seen"`
		EnrichedRisk float64  `json:"enriched_risk_score"`
		ThreatActors []string `json:"threat_actors"`
	}

	type ipSummary struct {
		SourceIP        string   `json:"source_ip"`
		EventCount      int      `json:"event_count"`
		MaxEnrichedRisk float64  `json:"max_enriched_risk"`
		ThreatTypes     []string `json:"threat_types"`
		ThreatActors    []string `json:"threat_actors"`
		FirstActivity   string   `json:"first_activity"`
		LastActivity    string   `json:"last_activity"`
		ThreatLevel     string   `json:"threat_level"`
	}

	type ipData struct {
		events []threatEvent
	}

	groups := make(map[string]*ipData)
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
		if groups[e.SourceIP] == nil {
			groups[e.SourceIP] = &ipData{}
		}
		groups[e.SourceIP].events = append(groups[e.SourceIP].events, e)
	}

	var results []ipSummary
	for ip, data := range groups {
		var maxRisk float64
		typeSet := make(map[string]bool)
		actorSet := make(map[string]bool)
		var firstAct, lastAct string

		for _, e := range data.events {
			if e.EnrichedRisk > maxRisk {
				maxRisk = e.EnrichedRisk
			}
			typeSet[e.ThreatType] = true
			for _, a := range e.ThreatActors {
				actorSet[a] = true
			}
			if firstAct == "" || e.FirstSeen < firstAct {
				firstAct = e.FirstSeen
			}
			if lastAct == "" || e.LastSeen > lastAct {
				lastAct = e.LastSeen
			}
		}

		var types []string
		for t := range typeSet {
			types = append(types, t)
		}
		sort.Strings(types)

		var actors []string
		for a := range actorSet {
			actors = append(actors, a)
		}
		sort.Strings(actors)

		if types == nil {
			types = []string{}
		}
		if actors == nil {
			actors = []string{}
		}

		count := len(data.events)
		var level string
		if count >= 5 || maxRisk >= 500.0 {
			level = "critical"
		} else if count >= 3 || maxRisk >= 300.0 {
			level = "high"
		} else if count >= 2 || maxRisk >= 150.0 {
			level = "medium"
		} else {
			level = "low"
		}

		results = append(results, ipSummary{
			SourceIP:        ip,
			EventCount:      count,
			MaxEnrichedRisk: maxRisk,
			ThreatTypes:     types,
			ThreatActors:    actors,
			FirstActivity:   firstAct,
			LastActivity:    lastAct,
			ThreatLevel:     level,
		})
	}

	sort.SliceStable(results, func(i, j int) bool {
		if results[i].MaxEnrichedRisk != results[j].MaxEnrichedRisk {
			return results[i].MaxEnrichedRisk > results[j].MaxEnrichedRisk
		}
		return results[i].SourceIP < results[j].SourceIP
	})

	for _, r := range results {
		b, _ := json.Marshal(r)
		fmt.Println(string(b))
	}
}
GOEOF

# Register track subcommand
sed -i '/case "diff"/a\	case "track": cmdTrack()' main.go

go build -o secsentinel .
