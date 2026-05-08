#!/bin/bash
set -e
cd /app

cat > enrich.go << 'GOEOF'
package main

import (
	"bufio"
	"encoding/json"
	"fmt"
	"net"
	"os"
	"sort"
	"strconv"
	"strings"
	"time"
)

func sevRank(s string) int {
	switch s {
	case "low": return 1
	case "medium": return 2
	case "high": return 3
	case "critical": return 4
	}
	return 0
}

func sevWeight(s string) float64 {
	switch s {
	case "low": return 5
	case "medium": return 10
	case "high": return 20
	case "critical": return 40
	}
	return 0
}

var fieldMultiplier = map[string]float64{
	"source_ip": 1.0, "dest_ip": 1.0, "dest_ips": 0.8,
	"compromised_hosts": 1.0, "ports_scanned": 0.6,
	"user": 1.0, "target_users": 0.8,
}

func freshnessFactor(ageHours, ttlHours float64) float64 {
	if ttlHours <= 0 { return 0 }
	frac := ageHours / ttlHours
	if frac >= 1.0 { return 0 }
	if frac >= 0.75 { return 0.5 }
	if frac >= 0.50 { return 0.7 }
	if frac >= 0.25 { return 0.9 }
	return 1.0
}

func maxFieldMult(fields map[string]bool) float64 {
	mx := 0.0
	for f := range fields {
		if m, ok := fieldMultiplier[f]; ok && m > mx { mx = m }
	}
	if mx == 0 { mx = 1.0 }
	return mx
}

type IOCEntry struct {
	ID            string   `json:"id"`
	Indicator     string   `json:"indicator"`
	IndicatorType string   `json:"indicator_type"`
	ThreatActor   string   `json:"threat_actor"`
	Confidence    float64  `json:"confidence"`
	Tags          []string `json:"tags"`
	Severity      string   `json:"severity"`
	LastUpdated   string   `json:"last_updated"`
	TTLHours      int      `json:"ttl_hours"`
}

type IOCMatch struct {
	IOCID         string   `json:"ioc_id"`
	Indicator     string   `json:"indicator"`
	IndicatorType string   `json:"indicator_type"`
	ThreatActor   string   `json:"threat_actor"`
	Confidence    float64  `json:"confidence"`
	Tags          []string `json:"tags"`
	MatchedFields []string `json:"matched_fields"`
}

func getStringField(m map[string]interface{}, key string) string {
	v, ok := m[key]
	if !ok { return "" }
	s, ok := v.(string)
	if !ok { return "" }
	return s
}

func getStringSliceField(m map[string]interface{}, key string) []string {
	v, ok := m[key]
	if !ok { return nil }
	arr, ok := v.([]interface{})
	if !ok { return nil }
	var result []string
	for _, elem := range arr {
		if s, ok := elem.(string); ok {
			result = append(result, s)
		}
	}
	return result
}

func getIntSliceField(m map[string]interface{}, key string) []int {
	v, ok := m[key]
	if !ok { return nil }
	arr, ok := v.([]interface{})
	if !ok { return nil }
	var result []int
	for _, elem := range arr {
		if f, ok := elem.(float64); ok {
			result = append(result, int(f))
		}
	}
	return result
}

func cmdEnrich() {
	args := os.Args[2:]
	var iocPath, refTimeStr string
	minConfidence := 0.0
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--ioc":
			if i+1 < len(args) { iocPath = args[i+1]; i++ }
		case "--reference-time":
			if i+1 < len(args) { refTimeStr = args[i+1]; i++ }
		case "--min-confidence":
			if i+1 < len(args) {
				f, err := strconv.ParseFloat(args[i+1], 64)
				if err == nil { minConfidence = f }
				i++
			}
		}
	}
	if iocPath == "" {
		fmt.Fprintln(os.Stderr, "Error: --ioc is required")
		os.Exit(1)
	}

	iocData, err := os.ReadFile(iocPath)
	if err != nil {
		fmt.Fprintf(os.Stderr, "Error: IOC file not found: %s\n", iocPath)
		os.Exit(1)
	}

	var iocs []IOCEntry
	if err := json.Unmarshal(iocData, &iocs); err != nil {
		fmt.Fprintf(os.Stderr, "Error: invalid IOC JSON: %v\n", err)
		os.Exit(2)
	}

	var globalRefTime time.Time
	hasGlobalRef := false
	if refTimeStr != "" {
		globalRefTime = parseTS(refTimeStr)
		hasGlobalRef = true
	}

	tagBonusMap := map[string]float64{
		"apt": 100.0, "ransomware": 75.0, "botnet": 50.0,
		"phishing": 30.0, "scanner": 25.0, "cryptominer": 20.0,
	}

	type enrichedOutput struct {
		data      map[string]interface{}
		enriched  float64
		firstSeen time.Time
		ttype     string
	}

	var results []enrichedOutput

	scanner := bufio.NewScanner(os.Stdin)
	scanner.Buffer(make([]byte, 1024*1024), 1024*1024)
	for scanner.Scan() {
		line := strings.TrimSpace(scanner.Text())
		if line == "" { continue }

		var threat map[string]interface{}
		if err := json.Unmarshal([]byte(line), &threat); err != nil {
			fmt.Fprintf(os.Stderr, "Error: malformed threat input: %v\n", err)
			os.Exit(2)
		}

		threatType := getStringField(threat, "threat_type")
		sourceIP := getStringField(threat, "source_ip")
		destIP := getStringField(threat, "dest_ip")
		userField := getStringField(threat, "user")
		destIPs := getStringSliceField(threat, "dest_ips")
		compromisedHosts := getStringSliceField(threat, "compromised_hosts")
		targetUsers := getStringSliceField(threat, "target_users")
		portsScanned := getIntSliceField(threat, "ports_scanned")

		var refTime time.Time
		if hasGlobalRef {
			refTime = globalRefTime
		} else {
			if threatType == "privilege_escalation" {
				refTime = parseTS(getStringField(threat, "timestamp"))
			} else {
				refTime = parseTS(getStringField(threat, "first_seen"))
			}
		}

		type validIOC struct {
			ioc    IOCEntry
			baseEC float64
			ff     float64
		}
		var valid []validIOC
		for _, ioc := range iocs {
			iocLU := parseTS(ioc.LastUpdated)
			ageH := float64(refTime.Unix()-iocLU.Unix()) / 3600.0
			ff := freshnessFactor(ageH, float64(ioc.TTLHours))
			if ff == 0 { continue }
			bec := ioc.Confidence * ff
			if bec < minConfidence { continue }
			valid = append(valid, validIOC{ioc, bec, ff})
		}

		type matchInfo struct {
			ioc    IOCEntry
			baseEC float64
			ff     float64
			fields map[string]bool
		}
		matchesByID := make(map[string]*matchInfo)

		for _, v := range valid {
			ioc := v.ioc
			if ioc.IndicatorType == "ipv4_cidr" { continue }
			matched := make(map[string]bool)
			switch ioc.IndicatorType {
			case "ipv4":
				if sourceIP == ioc.Indicator { matched["source_ip"] = true }
				if destIP != "" && destIP == ioc.Indicator { matched["dest_ip"] = true }
				for _, ip := range destIPs {
					if ip == ioc.Indicator { matched["dest_ips"] = true; break }
				}
				for _, ip := range compromisedHosts {
					if ip == ioc.Indicator { matched["compromised_hosts"] = true; break }
				}
			case "port":
				portNum, err := strconv.Atoi(ioc.Indicator)
				if err == nil {
					for _, p := range portsScanned {
						if p == portNum { matched["ports_scanned"] = true; break }
					}
				}
			case "user":
				if userField == ioc.Indicator { matched["user"] = true }
				for _, u := range targetUsers {
					if u == ioc.Indicator { matched["target_users"] = true; break }
				}
			}
			if len(matched) > 0 {
				if existing, ok := matchesByID[ioc.ID]; ok {
					for f := range matched { existing.fields[f] = true }
				} else {
					matchesByID[ioc.ID] = &matchInfo{ioc: ioc, baseEC: v.baseEC, ff: v.ff, fields: matched}
				}
			}
		}

		type fieldIPKey struct {
			field string
			ip    string
		}
		type cidrCand struct {
			ioc       IOCEntry
			baseEC    float64
			prefixLen int
			ff        float64
		}
		cidrCands := make(map[fieldIPKey][]cidrCand)

		for _, v := range valid {
			ioc := v.ioc
			if ioc.IndicatorType != "ipv4_cidr" { continue }
			_, network, err := net.ParseCIDR(ioc.Indicator)
			if err != nil { continue }
			ones, _ := network.Mask.Size()
			addCand := func(field, ipStr string) {
				if ipStr == "" { return }
				pip := net.ParseIP(ipStr)
				if pip == nil { return }
				if network.Contains(pip) {
					key := fieldIPKey{field, ipStr}
					cidrCands[key] = append(cidrCands[key], cidrCand{ioc, v.baseEC, ones, v.ff})
				}
			}
			addCand("source_ip", sourceIP)
			addCand("dest_ip", destIP)
			for _, ip := range destIPs { addCand("dest_ips", ip) }
			for _, ip := range compromisedHosts { addCand("compromised_hosts", ip) }
		}

		for key, cands := range cidrCands {
			sort.Slice(cands, func(i, j int) bool {
				if cands[i].prefixLen != cands[j].prefixLen {
					return cands[i].prefixLen > cands[j].prefixLen
				}
				if cands[i].baseEC != cands[j].baseEC {
					return cands[i].baseEC > cands[j].baseEC
				}
				return cands[i].ioc.ID < cands[j].ioc.ID
			})
			winner := cands[0]
			if existing, ok := matchesByID[winner.ioc.ID]; ok {
				existing.fields[key.field] = true
			} else {
				matchesByID[winner.ioc.ID] = &matchInfo{ioc: winner.ioc, baseEC: winner.baseEC, ff: winner.ff, fields: map[string]bool{key.field: true}}
			}
		}

		type scoredMatch struct {
			match    IOCMatch
			adjConf  float64
		}
		var scored []scoredMatch
		maxAdjConf := 0.0
		tagFreshness := make(map[string]float64)
		actors := make(map[string]bool)
		maxSevRank := 0
		maxSev := "none"
		typeSet := make(map[string]bool)
		var sevContrib float64

		for _, mi := range matchesByID {
			var fields []string
			for f := range mi.fields { fields = append(fields, f) }
			sort.Strings(fields)
			adjConf := mi.baseEC * maxFieldMult(mi.fields)
			scored = append(scored, scoredMatch{
				match: IOCMatch{
					IOCID: mi.ioc.ID, Indicator: mi.ioc.Indicator,
					IndicatorType: mi.ioc.IndicatorType, ThreatActor: mi.ioc.ThreatActor,
					Confidence: mi.ioc.Confidence, Tags: mi.ioc.Tags,
					MatchedFields: fields,
				},
				adjConf: adjConf,
			})
			if adjConf > maxAdjConf { maxAdjConf = adjConf }
			for _, t := range mi.ioc.Tags {
				if mi.ff > tagFreshness[t] { tagFreshness[t] = mi.ff }
			}
			actors[mi.ioc.ThreatActor] = true
			sr := sevRank(mi.ioc.Severity)
			if sr > maxSevRank { maxSevRank = sr; maxSev = mi.ioc.Severity }
			typeSet[mi.ioc.IndicatorType] = true
			sevContrib += sevWeight(mi.ioc.Severity)
		}

		sort.Slice(scored, func(i, j int) bool {
			if scored[i].adjConf != scored[j].adjConf {
				return scored[i].adjConf > scored[j].adjConf
			}
			return scored[i].match.IOCID < scored[j].match.IOCID
		})

		var iocMatches []IOCMatch
		for _, s := range scored {
			iocMatches = append(iocMatches, s.match)
		}

		riskScore, _ := threat["risk_score"].(float64)
		var tagBonus float64
		for tag, ff := range tagFreshness {
			if bonus, ok := tagBonusMap[tag]; ok { tagBonus += bonus * ff }
		}

		var multiVecBonus float64
		if len(typeSet) == 2 {
			multiVecBonus = 25.0
		} else if len(typeSet) >= 3 {
			multiVecBonus = 50.0
		}

		var actorCorrBonus float64
		numActors := len(actors)
		if numActors == 2 {
			actorCorrBonus = 15.0
		} else if numActors >= 3 {
			actorCorrBonus = 30.0
		}

		enrichedScore := riskScore
		if len(iocMatches) > 0 {
			enrichedScore = riskScore*(1.0+maxAdjConf) + tagBonus + multiVecBonus + sevContrib + actorCorrBonus
		}

		var actorList []string
		for a := range actors { actorList = append(actorList, a) }
		sort.Strings(actorList)

		if iocMatches == nil { iocMatches = []IOCMatch{} }
		if actorList == nil { actorList = []string{} }

		iocMatchesJSON, _ := json.Marshal(iocMatches)
		actorsJSON, _ := json.Marshal(actorList)

		threat["ioc_matches"] = json.RawMessage(iocMatchesJSON)
		threat["enriched_risk_score"] = enrichedScore
		threat["threat_actors"] = json.RawMessage(actorsJSON)
		threat["max_ioc_confidence"] = maxAdjConf
		threat["ioc_severity"] = maxSev

		var fs time.Time
		if threatType == "privilege_escalation" {
			fs = parseTS(getStringField(threat, "timestamp"))
		} else {
			fs = parseTS(getStringField(threat, "first_seen"))
		}

		results = append(results, enrichedOutput{
			data: threat, enriched: enrichedScore, firstSeen: fs, ttype: threatType,
		})
	}

	sort.SliceStable(results, func(i, j int) bool {
		if results[i].enriched != results[j].enriched {
			return results[i].enriched > results[j].enriched
		}
		if !results[i].firstSeen.Equal(results[j].firstSeen) {
			return results[i].firstSeen.Before(results[j].firstSeen)
		}
		return results[i].ttype < results[j].ttype
	})

	for _, r := range results {
		b, _ := json.Marshal(r.data)
		fmt.Println(string(b))
	}
}
GOEOF

sed -i '/case "respond"/a\	case "enrich": cmdEnrich()' main.go

go build -o secsentinel .
