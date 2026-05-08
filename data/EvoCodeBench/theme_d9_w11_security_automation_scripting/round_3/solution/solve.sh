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

		shadowSet := make(map[fieldIPKey]bool)
		for _, mi := range matchesByID {
			if mi.ioc.IndicatorType != "ipv4" { continue }
			for f := range mi.fields {
				switch f {
				case "source_ip":
					shadowSet[fieldIPKey{"source_ip", sourceIP}] = true
				case "dest_ip":
					shadowSet[fieldIPKey{"dest_ip", destIP}] = true
				case "dest_ips":
					for _, ip := range destIPs {
						if ip == mi.ioc.Indicator {
							shadowSet[fieldIPKey{"dest_ips", ip}] = true
						}
					}
				case "compromised_hosts":
					for _, ip := range compromisedHosts {
						if ip == mi.ioc.Indicator {
							shadowSet[fieldIPKey{"compromised_hosts", ip}] = true
						}
					}
				}
			}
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
				if shadowSet[fieldIPKey{field, ipStr}] { return }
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

cat > correlate.go << 'GOEOF'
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

func corrSevRank(s string) int {
	switch s {
	case "none": return 0
	case "low": return 1
	case "medium": return 2
	case "high": return 3
	case "critical": return 4
	}
	return 0
}

func corrSevName(r int) string {
	switch r {
	case 1: return "low"
	case 2: return "medium"
	case 3: return "high"
	case 4: return "critical"
	}
	return "none"
}

type unionFind struct {
	parent []int
	rank   []int
}

func newUnionFind(n int) *unionFind {
	p := make([]int, n)
	r := make([]int, n)
	for i := range p { p[i] = i }
	return &unionFind{parent: p, rank: r}
}

func (uf *unionFind) find(x int) int {
	if uf.parent[x] != x {
		uf.parent[x] = uf.find(uf.parent[x])
	}
	return uf.parent[x]
}

func (uf *unionFind) union(x, y int) {
	rx, ry := uf.find(x), uf.find(y)
	if rx == ry { return }
	if uf.rank[rx] < uf.rank[ry] { rx, ry = ry, rx }
	uf.parent[ry] = rx
	if uf.rank[rx] == uf.rank[ry] { uf.rank[rx]++ }
}

func cmdCorrelate() {
	args := os.Args[2:]
	var timeWindowStr, minSizeStr string
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--time-window":
			if i+1 < len(args) { timeWindowStr = args[i+1]; i++ }
		case "--min-campaign-size":
			if i+1 < len(args) { minSizeStr = args[i+1]; i++ }
		}
	}
	if timeWindowStr == "" {
		fmt.Fprintln(os.Stderr, "Error: --time-window is required")
		os.Exit(1)
	}
	timeWindow, err := strconv.Atoi(timeWindowStr)
	if err != nil {
		fmt.Fprintln(os.Stderr, "Error: invalid --time-window value")
		os.Exit(1)
	}
	minSize := 2
	if minSizeStr != "" {
		if v, err := strconv.Atoi(minSizeStr); err == nil && v > 0 { minSize = v }
	}

	type threatInfo struct {
		data    map[string]interface{}
		refTime time.Time
		actors  map[string]bool
		ttype   string
	}

	var threats []threatInfo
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
		var refTimeStr string
		if tt == "privilege_escalation" {
			refTimeStr = getStringField(t, "timestamp")
		} else {
			refTimeStr = getStringField(t, "first_seen")
		}
		refTime := parseTS(refTimeStr)

		actors := make(map[string]bool)
		if ta, ok := t["threat_actors"]; ok {
			if arr, ok := ta.([]interface{}); ok {
				for _, a := range arr {
					if s, ok := a.(string); ok { actors[s] = true }
				}
			}
		}
		threats = append(threats, threatInfo{data: t, refTime: refTime, actors: actors, ttype: tt})
	}

	n := len(threats)
	if n == 0 { return }

	uf := newUnionFind(n)
	for i := 0; i < n; i++ {
		for j := i + 1; j < n; j++ {
			shared := false
			for a := range threats[i].actors {
				if threats[j].actors[a] { shared = true; break }
			}
			if !shared { continue }
			diff := math.Abs(threats[i].refTime.Sub(threats[j].refTime).Seconds())
			if diff <= float64(timeWindow)*60.0 {
				uf.union(i, j)
			}
		}
	}

	components := make(map[int][]int)
	for i := 0; i < n; i++ {
		root := uf.find(i)
		components[root] = append(components[root], i)
	}

	type campInfo struct {
		indices   []int
		earliest  time.Time
		minTT     string
		linkCount int
		propScore float64
	}
	var camps []campInfo
	for _, indices := range components {
		if len(indices) < minSize { continue }
		earliest := threats[indices[0]].refTime
		for _, idx := range indices[1:] {
			if threats[idx].refTime.Before(earliest) { earliest = threats[idx].refTime }
		}
		minTT := threats[indices[0]].ttype
		for _, idx := range indices[1:] {
			if threats[idx].ttype < minTT { minTT = threats[idx].ttype }
		}
		linkCount := 0
		propScore := 0.0
		for a := 0; a < len(indices); a++ {
			for b := a + 1; b < len(indices); b++ {
				ti, tj := indices[a], indices[b]
				sharedCount := 0
				for act := range threats[ti].actors {
					if threats[tj].actors[act] { sharedCount++ }
				}
				if sharedCount == 0 { continue }
				diff := math.Abs(threats[ti].refTime.Sub(threats[tj].refTime).Seconds())
				if diff <= float64(timeWindow)*60.0 {
					linkCount++
					mult := 0.05
					if sharedCount >= 2 { mult = 0.1 }
					ersI, _ := threats[ti].data["enriched_risk_score"].(float64)
					ersJ, _ := threats[tj].data["enriched_risk_score"].(float64)
					propScore += (ersI + ersJ) * mult
				}
			}
		}
		camps = append(camps, campInfo{indices: indices, earliest: earliest, minTT: minTT, linkCount: linkCount, propScore: propScore})
	}

	sort.Slice(camps, func(i, j int) bool {
		if !camps[i].earliest.Equal(camps[j].earliest) {
			return camps[i].earliest.Before(camps[j].earliest)
		}
		return camps[i].minTT < camps[j].minTT
	})

	type campOutput struct {
		id           string
		data         map[string]interface{}
		combinedRisk float64
		cohesion     float64
	}

	var outputs []campOutput
	for ci, camp := range camps {
		id := fmt.Sprintf("CAMP-%03d", ci+1)

		var combinedRisk float64
		allActorsSet := make(map[string]bool)
		var sharedActorsSet map[string]bool
		threatTypesSet := make(map[string]bool)
		maxSevR := 0
		var earliest, latest time.Time

		for j, idx := range camp.indices {
			t := threats[idx]
			if ers, ok := t.data["enriched_risk_score"].(float64); ok {
				combinedRisk += ers
			}
			for a := range t.actors { allActorsSet[a] = true }
			if j == 0 {
				sharedActorsSet = make(map[string]bool)
				for a := range t.actors { sharedActorsSet[a] = true }
			} else {
				next := make(map[string]bool)
				for a := range sharedActorsSet {
					if t.actors[a] { next[a] = true }
				}
				sharedActorsSet = next
			}
			threatTypesSet[t.ttype] = true
			sev := getStringField(t.data, "ioc_severity")
			if r := corrSevRank(sev); r > maxSevR { maxSevR = r }
			if j == 0 || t.refTime.Before(earliest) { earliest = t.refTime }
			if j == 0 || t.refTime.After(latest) { latest = t.refTime }
		}

		sortedIndices := make([]int, len(camp.indices))
		copy(sortedIndices, camp.indices)
		sort.Slice(sortedIndices, func(a, b int) bool {
			ersA, _ := threats[sortedIndices[a]].data["enriched_risk_score"].(float64)
			ersB, _ := threats[sortedIndices[b]].data["enriched_risk_score"].(float64)
			if ersA != ersB { return ersA > ersB }
			if !threats[sortedIndices[a]].refTime.Equal(threats[sortedIndices[b]].refTime) {
				return threats[sortedIndices[a]].refTime.Before(threats[sortedIndices[b]].refTime)
			}
			return threats[sortedIndices[a]].ttype < threats[sortedIndices[b]].ttype
		})
		var sortedThreats []interface{}
		for _, idx := range sortedIndices {
			sortedThreats = append(sortedThreats, threats[idx].data)
		}

		var allActors, sharedActors, threatTypes []string
		for a := range allActorsSet { allActors = append(allActors, a) }
		sort.Strings(allActors)
		for a := range sharedActorsSet { sharedActors = append(sharedActors, a) }
		sort.Strings(sharedActors)
		for t := range threatTypesSet { threatTypes = append(threatTypes, t) }
		sort.Strings(threatTypes)
		if allActors == nil { allActors = []string{} }
		if sharedActors == nil { sharedActors = []string{} }
		if threatTypes == nil { threatTypes = []string{} }
		if sortedThreats == nil { sortedThreats = []interface{}{} }

		timeSpan := latest.Sub(earliest).Seconds() / 60.0

		nT := len(camp.indices)
		cohesion := 0.0
		if nT >= 2 {
			cohesion = float64(camp.linkCount) / (float64(nT) * float64(nT-1) / 2.0)
		}

		result := map[string]interface{}{
			"campaign_id":       id,
			"threat_count":      nT,
			"threat_types":      threatTypes,
			"shared_actors":     sharedActors,
			"all_actors":        allActors,
			"combined_risk":     combinedRisk,
			"direct_link_count": camp.linkCount,
			"cohesion":          cohesion,
			"propagation_score": camp.propScore,
			"max_severity":      corrSevName(maxSevR),
			"time_span_minutes": timeSpan,
			"earliest":          earliest.Format(time.RFC3339),
			"latest":            latest.Format(time.RFC3339),
			"threats":           sortedThreats,
		}
		outputs = append(outputs, campOutput{id: id, data: result, combinedRisk: combinedRisk, cohesion: cohesion})
	}

	sort.Slice(outputs, func(i, j int) bool {
		if outputs[i].combinedRisk != outputs[j].combinedRisk {
			return outputs[i].combinedRisk > outputs[j].combinedRisk
		}
		if outputs[i].cohesion != outputs[j].cohesion {
			return outputs[i].cohesion > outputs[j].cohesion
		}
		return outputs[i].id < outputs[j].id
	})

	for _, out := range outputs {
		b, _ := json.Marshal(out.data)
		fmt.Println(string(b))
	}
}
GOEOF

sed -i '/case "enrich"/a\	case "correlate": cmdCorrelate()' main.go

go build -o secsentinel .
