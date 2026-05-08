#!/bin/bash
set -e
cd /app

cat > alert.go << 'GOEOF'
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"math"
	"os"
	"regexp"
	"sort"
	"strings"
	"strconv"
	"time"
)

type alertRule struct {
	ID         string         `json:"id"`
	Name       string         `json:"name"`
	Priority   int            `json:"priority"`
	Conditions alertCondition `json:"conditions"`
}

type alertCondition struct {
	ThreatTypes    []string `json:"threat_types"`
	MinEnrichedRisk *float64 `json:"min_enriched_risk"`
	MinSevRank     *int     `json:"min_severity_rank"`
	ActorPattern   *string  `json:"actor_pattern"`
}

func cmdAlert() {
	args := os.Args[2:]
	var rulesFile string
	dedupWindow := 0
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--rules":
			if i+1 < len(args) { rulesFile = args[i+1]; i++ }
		case "--dedup-window":
			if i+1 < len(args) {
				if v, err := strconv.Atoi(args[i+1]); err == nil { dedupWindow = v }
				i++
			}
		}
	}
	if rulesFile == "" {
		fmt.Fprintln(os.Stderr, "Error: --rules is required")
		os.Exit(1)
	}

	rulesData, err := os.ReadFile(rulesFile)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: cannot read rules file: %v\n", err)
		os.Exit(1)
	}
	var rules []alertRule
	if err := json.Unmarshal(rulesData, &rules); err != nil {
		fmt.Fprintf(os.Stderr, "Error: invalid rules JSON: %v\n", err)
		os.Exit(1)
	}

	var compiledPatterns []*regexp.Regexp
	for _, r := range rules {
		if r.Conditions.ActorPattern != nil {
			p := *r.Conditions.ActorPattern
			re, err := regexp.Compile("^" + p + "$")
			if err != nil {
				fmt.Fprintf(os.Stderr, "Error: invalid regex in rule %s: %v\n", r.ID, err)
				os.Exit(1)
			}
			compiledPatterns = append(compiledPatterns, re)
		} else {
			compiledPatterns = append(compiledPatterns, nil)
		}
	}

	type dedupKey struct {
		ruleID   string
		sourceIP string
	}
	type dedupEntry struct {
		alertJSON map[string]interface{}
		ers       float64
		refTime   time.Time
		idx       int
	}
	dedupMap := make(map[dedupKey][]*dedupEntry)
	var outputOrder []*dedupEntry

	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 1024*1024), 1024*1024)
	threatIdx := 0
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
		sourceIP := getStringField(t, "source_ip")

		var actors []string
		if ta, ok := t["threat_actors"]; ok {
			if arr, ok := ta.([]interface{}); ok {
				for _, a := range arr {
					if s, ok := a.(string); ok { actors = append(actors, s) }
				}
			}
		}

		for ri, rule := range rules {
			// Check threat_types
			if len(rule.Conditions.ThreatTypes) > 0 {
				found := false
				for _, ct := range rule.Conditions.ThreatTypes {
					if ct == tt { found = true; break }
				}
				if !found { continue }
			}

			// Check min_enriched_risk
			if rule.Conditions.MinEnrichedRisk != nil {
				if ers < *rule.Conditions.MinEnrichedRisk { continue }
			}

			// Check min_severity_rank
			if rule.Conditions.MinSevRank != nil {
				if sevRank(iocSev) < *rule.Conditions.MinSevRank { continue }
			}

			// Check actor_pattern
			var matchedActors []string
			if compiledPatterns[ri] != nil {
				if len(actors) == 0 { continue }
				for _, a := range actors {
					if compiledPatterns[ri].MatchString(a) {
						matchedActors = append(matchedActors, a)
					}
				}
				if len(matchedActors) == 0 { continue }
				sort.Strings(matchedActors)
			} else {
				matchedActors = make([]string, len(actors))
				copy(matchedActors, actors)
				sort.Strings(matchedActors)
			}
			if matchedActors == nil { matchedActors = []string{} }

			alertObj := map[string]interface{}{
				"rule_id":             rule.ID,
				"rule_name":           rule.Name,
				"alert_priority":      float64(rule.Priority) * ers,
				"threat_type":         tt,
				"source_ip":           sourceIP,
				"enriched_risk_score": ers,
				"ioc_severity":        iocSev,
				"reference_time":      refStr,
				"matched_actors":      matchedActors,
			}

			if dedupWindow > 0 {
				dk := dedupKey{ruleID: rule.ID, sourceIP: sourceIP}
				if existingEntries, ok := dedupMap[dk]; ok {
					for _, existing := range existingEntries {
						diff := math.Abs(refTime.Sub(existing.refTime).Seconds())
						if diff <= float64(dedupWindow)*60.0 {
							if ers > existing.ers {
								existing.alertJSON = alertObj
								existing.ers = ers
								existing.refTime = refTime
							}
							goto nextRule
						}
					}
				}
				entry := &dedupEntry{
					alertJSON: alertObj,
					ers:       ers,
					refTime:   refTime,
					idx:       threatIdx,
				}
				dedupMap[dk] = append(dedupMap[dk], entry)
				outputOrder = append(outputOrder, entry)
			} else {
				b, _ := json.Marshal(alertObj)
				fmt.Println(string(b))
			}
		nextRule:
		}
		threatIdx++
	}

	if dedupWindow > 0 {
		for _, entry := range outputOrder {
			b, _ := json.Marshal(entry.alertJSON)
			fmt.Println(string(b))
		}
	}
}
GOEOF

sed -i '/case "snapshot"/a\	case "alert": cmdAlert()' main.go

go build -o secsentinel .
